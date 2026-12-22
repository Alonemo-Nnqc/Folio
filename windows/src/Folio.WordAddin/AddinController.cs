using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Office.Core;
using Word = Microsoft.Office.Interop.Word;

namespace Folio.WordAddin
{
    internal sealed class StyleOption
    {
        public string Raw;
        public string Name;
    }

    /// <summary>
    /// The add-in's brain: ribbon actions, the command long poll, the tracker that announces open Word documents
    /// to Folio, and document sync. UI-thread-only state is marked; network work always runs on the thread pool.
    /// </summary>
    internal sealed class AddinController
    {
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern int MessageBoxW(IntPtr hWnd, string text, string caption, uint type);

        [DllImport("user32.dll")]
        static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll")]
        static extern bool SetForegroundWindow(IntPtr hWnd);

        static readonly string[] KnownStyles = ["gbt7714", "apa", "ieee", "mla", "chicago", "harvard", "vancouver", "nature"];

        readonly Word.Application _app;
        readonly UiThreadDispatcher _ui;
        readonly WordDocumentService _service;
        readonly WordBridgeClient _bridge = new WordBridgeClient();
        volatile bool _running;
        Thread _commandThread, _trackerThread;

        // UI thread state
        IRibbonUI _ribbon;
        string _defaultStyle;
        List<StyleOption> _styles = DefaultStyles();
        readonly Dictionary<string, long> _trackedSessions = new Dictionary<string, long>(StringComparer.Ordinal);
        readonly Dictionary<string, long> _scannedDocs = new Dictionary<string, long>(StringComparer.Ordinal);
        string _lastActiveSession;
        readonly HashSet<string> _syncing = new HashSet<string>(StringComparer.Ordinal);
        readonly Dictionary<string, List<Action<bool, string>>> _syncCallbacks = new Dictionary<string, List<Action<bool, string>>>(StringComparer.Ordinal);

        sealed class PendingSync
        {
            public Word.Document Document;
            public List<Action<bool, string>> Callbacks = new List<Action<bool, string>>();
        }

        readonly Dictionary<string, PendingSync> _pendingSyncs = new Dictionary<string, PendingSync>(StringComparer.Ordinal);

        public AddinController(Word.Application app, UiThreadDispatcher ui)
        {
            _app = app;
            _ui = ui;
            _service = new WordDocumentService(app);
        }

        static List<StyleOption> DefaultStyles() => new List<StyleOption>
        {
            new StyleOption { Raw = "gbt7714", Name = "GB/T 7714-2015" },
            new StyleOption { Raw = "apa", Name = "APA 7th edition" },
            new StyleOption { Raw = "ieee", Name = "IEEE" },
            new StyleOption { Raw = "mla", Name = "MLA 9th edition" },
            new StyleOption { Raw = "chicago", Name = "Chicago 18th edition" },
            new StyleOption { Raw = "harvard", Name = "Harvard" },
            new StyleOption { Raw = "vancouver", Name = "Vancouver" },
            new StyleOption { Raw = "nature", Name = "Nature" },
        };

        static long NowMilliseconds => Stopwatch.GetTimestamp() * 1000 / Stopwatch.Frequency;

        static string NormalizeStyle(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return null;
            string style = raw.Trim().ToLowerInvariant();
            return KnownStyles.Contains(style) ? style : null;
        }

        // MARK: Ribbon accessors

        public void AttachRibbon(IRibbonUI ribbon)
        {
            _ribbon = ribbon;
            InvalidateStyles();
        }

        public void InvalidateStyles()
        {
            try { _ribbon?.InvalidateControl("folioStyle"); } catch { }
        }

        public int StyleCount => _styles.Count;

        public string StyleLabel(int index) => index >= 0 && index < _styles.Count ? _styles[index].Name : "";

        public string StyleId(int index) => index >= 0 && index < _styles.Count ? _styles[index].Raw : "";

        public int SelectedStyleIndex()
        {
            string current = null;
            var doc = _service.ActiveDocument();
            if (doc != null) current = NormalizeStyle(_service.GetStyle(doc));
            current = current ?? _defaultStyle;
            if (current != null)
            {
                int index = _styles.FindIndex(s => s.Raw == current);
                if (index >= 0) return index;
            }
            return 0;
        }

        // MARK: Lifecycle

        public void Start()
        {
            if (_running) return;
            _running = true;
            _commandThread = new Thread(CommandLoop) { IsBackground = true, Name = "Folio Word commands" };
            _commandThread.Start();
            _trackerThread = new Thread(TrackerLoop) { IsBackground = true, Name = "Folio Word tracker" };
            _trackerThread.Start();
            Task.Run(() => PingStyles());
            Log.Write("Started");
        }

        public void Stop()
        {
            if (!_running) return;
            _running = false;
            // Folio keeps a Word document's collection in memory while Word runs: drop them as Word goes away.
            foreach (var session in _trackedSessions.Keys.ToList())
            {
                try { _bridge.CloseSession(session); } catch { }
            }
            _trackedSessions.Clear();
        }

        void PingStyles()
        {
            try
            {
                var ping = _bridge.Ping();
                if (ping == null || !ping.Ok) return;
                var styles = new List<StyleOption>();
                if (ping.Styles != null)
                {
                    foreach (var style in ping.Styles)
                    {
                        if (string.IsNullOrWhiteSpace(style.Raw)) continue;
                        styles.Add(new StyleOption
                        {
                            Raw = style.Raw.Trim().ToLowerInvariant(),
                            Name = string.IsNullOrWhiteSpace(style.Name) ? style.Raw : style.Name,
                        });
                    }
                }
                _ui.Post(() =>
                {
                    if (styles.Count > 0) _styles = styles;
                    _defaultStyle = NormalizeStyle(ping.DefaultStyle);
                    InvalidateStyles();
                });
            }
            catch (Exception e) { Log.Write("PingStyles: " + e.Message); }
        }

        void CommandLoop()
        {
            bool pinged = false;
            while (_running)
            {
                try
                {
                    var envelope = _bridge.NextCommand(20);
                    if (!_running) break;
                    if (envelope != null && envelope.Command != null)
                    {
                        pinged = true;
                        var command = envelope.Command;
                        _ui.Post(() => HandleCommand(command));
                        continue;
                    }
                    if (_bridge.LastStatus == 200)
                    {
                        if (!pinged)
                        {
                            pinged = true;
                            PingStyles();
                        }
                    }
                    else
                    {
                        pinged = false;
                        Thread.Sleep(2500);
                    }
                }
                catch (Exception e)
                {
                    Log.Write("CommandLoop: " + e.Message);
                    Thread.Sleep(2000);
                }
            }
        }

        void TrackerLoop()
        {
            while (_running)
            {
                try { _ui.Post(TrackerTick); } catch (Exception e) { Log.Write("TrackerLoop: " + e.Message); }
                for (int i = 0; i < 20 && _running; i++) Thread.Sleep(100);
            }
        }

        void TrackerTick()
        {
            if (!_running) return;
            try
            {
                var active = _service.ActiveDocument();
                var open = new List<KeyValuePair<string, Word.Document>>();
                foreach (var doc in _service.OpenDocuments())
                {
                    string sessionId = null;
                    try { sessionId = _service.GetDocumentProperty(doc, FieldCodes.SessionProperty); } catch { }
                    if (!string.IsNullOrWhiteSpace(sessionId))
                    {
                        open.Add(new KeyValuePair<string, Word.Document>(sessionId.Trim(), doc));
                        continue;
                    }
                    string fullName = _service.DocumentFullName(doc);
                    if (fullName.Length == 0) continue;
                    long last;
                    if (_scannedDocs.TryGetValue(fullName, out last) && NowMilliseconds - last < 15000) continue;
                    _scannedDocs[fullName] = NowMilliseconds;
                    try
                    {
                        if (_service.HasFolioFields(doc))
                        {
                            sessionId = _service.EnsureSessionId(doc);
                            open.Add(new KeyValuePair<string, Word.Document>(sessionId, doc));
                        }
                    }
                    catch (Exception e) { Log.Write("Scan doc: " + e.Message); }
                }
                var seen = new HashSet<string>(open.Select(p => p.Key), StringComparer.Ordinal);
                foreach (var pair in open)
                {
                    // Sync a document when it is first seen, again when its fields change, and every 30 s to stay in step
                    // with Folio (which keeps its sessions in memory only; a restarted Folio gets them back here).
                    long announced;
                    if (_trackedSessions.TryGetValue(pair.Key, out announced) && NowMilliseconds - announced < 30000) continue;
                    string session = pair.Key;
                    _trackedSessions[session] = NowMilliseconds;
                    try
                    {
                        if (_service.HasFolioFields(pair.Value))
                            SyncDocument(pair.Value, (ok, error) =>
                            {
                                if (ok || !_trackedSessions.ContainsKey(session)) return;
                                _trackedSessions[session] = 0;
                            });
                    }
                    catch (Exception e) { Log.Write("Announce doc: " + e.Message); }
                }
                foreach (var id in _trackedSessions.Keys.Where(id => !seen.Contains(id)).ToList())
                {
                    _trackedSessions.Remove(id);
                    string closing = id;
                    Task.Run(() => _bridge.CloseSession(closing));
                }

                string activeSession = null;
                if (active != null)
                {
                    try { activeSession = _service.GetDocumentProperty(active, FieldCodes.SessionProperty); } catch { }
                    activeSession = string.IsNullOrWhiteSpace(activeSession) ? null : activeSession.Trim();
                }
                if (!string.Equals(activeSession, _lastActiveSession, StringComparison.Ordinal))
                {
                    _lastActiveSession = activeSession;
                    string id = activeSession;
                    Task.Run(() => _bridge.Active(id));
                    InvalidateStyles();
                }
            }
            catch (Exception e)
            {
                if (!(e is COMException)) Log.Write("TrackerTick: " + e.Message);
            }
        }

        // MARK: Ribbon actions (UI thread)

        public void OnCiteClicked()
        {
            var doc = _service.ActiveDocument();
            if (doc == null)
            {
                ShowMessage("请先打开 Word 文档。");
                return;
            }
            try
            {
                var selection = _service.ActiveSelection();
                if (selection == null)
                {
                    ShowMessage("没有可用的 Word 选区。");
                    return;
                }
                var selectionRange = selection.Range;
                var existing = _service.FindCitationFieldAt(doc, selectionRange);
                string instruction = existing != null ? _service.FieldInstruction(existing) : null;
                string requestId = Guid.NewGuid().ToString("N").Substring(0, 12);
                string bookmarkName = existing != null
                    ? _service.AddBookmarkAroundField(doc, existing, requestId)
                    : _service.AddBookmark(doc, doc.Range(selectionRange.Start, selectionRange.Start), requestId);
                var request = new WordCiteRequest
                {
                    RequestId = requestId,
                    SessionId = _service.EnsureSessionId(doc),
                    DocumentName = _service.DocumentName(doc),
                    Style = NormalizeStyle(_service.GetStyle(doc)),
                    Instruction = instruction,
                };
                Task.Run(() =>
                {
                    var response = _bridge.Cite(request);
                    if (response != null && response.Ok) return;
                    string error = response != null && !string.IsNullOrEmpty(response.Error) ? response.Error : null;
                    _ui.Post(() =>
                    {
                        _service.DeleteBookmark(doc, bookmarkName);
                        ShowMessage(error ?? "无法连接 Folio。请先启动 Folio，然后再试。");
                    });
                });
            }
            catch (Exception e)
            {
                Log.Write("OnCiteClicked: " + e);
                ShowMessage(e.Message);
            }
        }

        public void OnRefreshClicked()
        {
            var doc = _service.ActiveDocument();
            if (doc == null)
            {
                ShowMessage("请先打开 Word 文档。");
                return;
            }
            SyncDocument(doc, (ok, error) =>
            {
                if (!ok) ShowMessage(error ?? "刷新引用失败。");
                else InvalidateStyles();
            });
        }

        public void OnBibliographyClicked()
        {
            var doc = _service.ActiveDocument();
            if (doc == null)
            {
                ShowMessage("请先打开 Word 文档。");
                return;
            }
            try
            {
                var snapshot = _service.Snapshot(doc);
                if (snapshot.BibliographyFieldIndex == 0)
                {
                    var selection = _service.ActiveSelection();
                    int position = selection != null ? selection.Start : 0;
                    _service.InsertBibliographyField(doc, doc.Range(position, position));
                }
                SyncDocument(doc, (ok, error) =>
                {
                    if (!ok) ShowMessage(error ?? "更新参考文献失败。");
                });
            }
            catch (Exception e)
            {
                Log.Write("OnBibliographyClicked: " + e);
                ShowMessage(e.Message);
            }
        }

        public void OnStyleSelected(string selectedId)
        {
            string raw = NormalizeStyle(selectedId);
            if (raw == null) return;
            var doc = _service.ActiveDocument();
            if (doc == null) return;
            try
            {
                _service.SetStyle(doc, raw);
                SyncDocument(doc, (ok, error) =>
                {
                    if (!ok) ShowMessage(error ?? "更新引用样式失败。");
                });
            }
            catch (Exception e)
            {
                Log.Write("OnStyleSelected: " + e);
                ShowMessage(e.Message);
            }
        }

        public void OnOpenFolioClicked()
        {
            try
            {
                var processes = Process.GetProcessesByName("Folio");
                var windowed = processes.FirstOrDefault(p => p.MainWindowHandle != IntPtr.Zero);
                if (windowed != null)
                {
                    ShowWindow(windowed.MainWindowHandle, 9); // SW_RESTORE
                    SetForegroundWindow(windowed.MainWindowHandle);
                    return;
                }
                string addinDirectory = System.IO.Path.GetDirectoryName(typeof(AddinController).Assembly.Location);
                string exe = System.IO.Path.GetFullPath(System.IO.Path.Combine(addinDirectory ?? "", "..", "Folio.exe"));
                if (System.IO.File.Exists(exe))
                {
                    Process.Start(new ProcessStartInfo(exe) { UseShellExecute = true });
                    return;
                }
                ShowMessage("找不到 Folio 程序。请先启动 Folio。");
            }
            catch (Exception e)
            {
                Log.Write("OnOpenFolioClicked: " + e);
                ShowMessage(e.Message);
            }
        }

        public void OnAboutClicked()
        {
            ShowMessage("Folio Word 加载项\n\n在 Word 中插入、编辑和刷新 Folio 引用与参考文献。\n\n引用插入、域代码与参考文献刷新的思路借鉴了 Zotero 的 Word 引用插件（Zotero Citation）。\nhttps://www.zotero.org/support/word_processor_plugin_usage");
        }

        void ShowMessage(string text)
        {
            if (string.IsNullOrEmpty(text)) return;
            try { MessageBoxW(IntPtr.Zero, text, "Folio", 0x40); } catch { }
        }

        // MARK: Document sync

        void SyncDocument(Word.Document doc, Action<bool, string> onDone)
        {
            if (doc == null)
            {
                onDone?.Invoke(false, "没有 Word 文档。");
                return;
            }
            FieldSnapshot snapshot;
            try { snapshot = _service.Snapshot(doc); }
            catch (Exception e)
            {
                Log.Write("Snapshot: " + e);
                onDone?.Invoke(false, e.Message);
                return;
            }
            string key = snapshot.SessionId;
            if (_syncing.Contains(key))
            {
                PendingSync pending;
                if (!_pendingSyncs.TryGetValue(key, out pending))
                {
                    pending = new PendingSync { Document = doc };
                    _pendingSyncs[key] = pending;
                }
                if (onDone != null) pending.Callbacks.Add(onDone);
                return;
            }
            var callbacks = new List<Action<bool, string>>();
            if (onDone != null) callbacks.Add(onDone);
            StartSync(snapshot, callbacks);
        }

        void StartSync(FieldSnapshot snapshot, List<Action<bool, string>> callbacks)
        {
            string key = snapshot.SessionId;
            _syncing.Add(key);
            if (callbacks.Count > 0) _syncCallbacks[key] = callbacks;
            var request = new WordSyncRequest
            {
                SessionId = snapshot.SessionId,
                DocumentName = snapshot.DocumentName,
                Style = NormalizeStyle(snapshot.Style),
                Clusters = snapshot.Citations,
                IncludeBibliography = snapshot.BibliographyFieldIndex > 0,
            };
            Task.Run(() =>
            {
                WordSyncResponse response = null;
                string error = null;
                try
                {
                    response = _bridge.Sync(request);
                    if (response == null)
                        error = _bridge.LastStatus == 0 ? "无法连接 Folio。请先启动 Folio。" : "Folio 未返回排版结果。";
                }
                catch (Exception e) { error = e.Message; }
                _ui.Post(() => FinishSync(key, snapshot, response, error));
            });
        }

        void FinishSync(string key, FieldSnapshot snapshot, WordSyncResponse response, string error)
        {
            bool ok = response != null && response.Ok;
            if (ok)
            {
                try { ApplySync(snapshot, response); }
                catch (Exception e)
                {
                    Log.Write("ApplySync: " + e);
                    ok = false;
                    error = e.Message;
                }
            }
            else if (string.IsNullOrEmpty(error))
            {
                error = response != null ? response.Error : "刷新失败";
            }
            InvalidateStyles();
            _syncing.Remove(key);

            List<Action<bool, string>> callbacks;
            if (_syncCallbacks.TryGetValue(key, out callbacks))
            {
                _syncCallbacks.Remove(key);
                foreach (var callback in callbacks)
                {
                    try { callback(ok, error); } catch (Exception e) { Log.Write(e); }
                }
            }

            PendingSync pending;
            if (_pendingSyncs.TryGetValue(key, out pending))
            {
                _pendingSyncs.Remove(key);
                FieldSnapshot fresh = null;
                try { fresh = _service.Snapshot(pending.Document); } catch { }
                if (fresh != null)
                {
                    StartSync(fresh, pending.Callbacks);
                }
                else
                {
                    foreach (var callback in pending.Callbacks)
                    {
                        try { callback(false, "文档已关闭。"); } catch (Exception e) { Log.Write(e); }
                    }
                }
            }
        }

        void ApplySync(FieldSnapshot snapshot, WordSyncResponse response)
        {
            var doc = snapshot.Document;
            string style = NormalizeStyle(response.Style);
            if (style != null && !string.Equals(snapshot.Style, style, StringComparison.OrdinalIgnoreCase))
            {
                try { _service.SetStyle(doc, style); } catch (Exception e) { Log.Write("SetStyle: " + e.Message); }
            }
            var expected = new Dictionary<int, string>();
            foreach (var citation in snapshot.Citations)
                expected[citation.FieldIndex] = (citation.Instruction ?? "").Trim();
            if (response.Clusters != null)
            {
                foreach (var result in response.Clusters)
                {
                    string instruction;
                    if (!expected.TryGetValue(result.FieldIndex, out instruction)) continue;
                    var field = _service.FieldAt(doc, result.FieldIndex);
                    if (field == null) continue;
                    if (!string.Equals(_service.FieldInstruction(field), instruction, StringComparison.Ordinal)) continue;
                    _service.WriteFieldResult(doc, field, result.PlainText, result.Runs);
                }
            }
            if (snapshot.BibliographyFieldIndex > 0)
            {
                var field = _service.FieldAt(doc, snapshot.BibliographyFieldIndex);
                if (field != null && FieldCodes.IsBibliography(_service.FieldInstruction(field)))
                    _service.WriteBibliographyResult(doc, field, response.Bibliography);
            }
        }

        // MARK: Commands from Folio

        void HandleCommand(WordCommand command)
        {
            if (command == null || string.IsNullOrEmpty(command.Id)) return;
            try
            {
                switch (command.Type)
                {
                    case CommandTypes.ApplyCitation:
                        HandleApplyCitation(command);
                        break;
                    case CommandTypes.CancelCite:
                        {
                            string bookmark = FieldCodes.BookmarkName(command.RequestId ?? "");
                            var doc = FindDocumentWithBookmark(bookmark);
                            if (doc != null) _service.DeleteBookmark(doc, bookmark);
                            Complete(command.Id, true, null);
                            break;
                        }
                    case CommandTypes.Refresh:
                        {
                            var doc = _service.ActiveDocument();
                            if (doc == null) { Complete(command.Id, false, "没有打开的 Word 文档。"); break; }
                            SyncDocument(doc, (ok, error) => Complete(command.Id, ok, error));
                            break;
                        }
                    case CommandTypes.SetStyle:
                        {
                            var doc = _service.ActiveDocument();
                            if (doc == null) { Complete(command.Id, false, "没有打开的 Word 文档。"); break; }
                            string style = NormalizeStyle(command.Style);
                            if (style == null) { Complete(command.Id, false, "未知的引用样式。"); break; }
                            _service.SetStyle(doc, style);
                            InvalidateStyles();
                            SyncDocument(doc, (ok, error) => Complete(command.Id, ok, error));
                            break;
                        }
                    case CommandTypes.QuickCite:
                        HandleQuickCite(command);
                        break;
                    default:
                        Complete(command.Id, false, "未知命令：" + command.Type);
                        break;
                }
            }
            catch (Exception e)
            {
                Log.Write("HandleCommand " + command.Type + ": " + e);
                Complete(command.Id, false, e.Message);
            }
        }

        void HandleApplyCitation(WordCommand command)
        {
            string bookmark = FieldCodes.BookmarkName(command.RequestId ?? "");
            var doc = FindDocumentWithBookmark(bookmark);
            if (doc == null)
            {
                Complete(command.Id, false, "找不到引用位置，可能文档已关闭或位置已失效。");
                return;
            }
            string error;
            if (!_service.ApplyCitationAtBookmark(doc, bookmark, command.Instruction, out error))
            {
                Complete(command.Id, false, error);
                return;
            }
            SyncDocument(doc, (ok, err) => Complete(command.Id, ok, err));
        }

        void HandleQuickCite(WordCommand command)
        {
            var doc = _service.ActiveDocument();
            if (doc == null) { Complete(command.Id, false, "请先在 Word 中打开文档并放置光标。"); return; }
            var selection = _service.ActiveSelection();
            if (selection == null) { Complete(command.Id, false, "没有可用的 Word 选区。"); return; }
            var selectionRange = selection.Range;
            var existing = _service.FindCitationFieldAt(doc, selectionRange);
            string existingInstruction = existing != null ? _service.FieldInstruction(existing) : null;
            string requestId = Guid.NewGuid().ToString("N").Substring(0, 12);
            string bookmark = existing != null
                ? _service.AddBookmarkAroundField(doc, existing, requestId)
                : _service.AddBookmark(doc, doc.Range(selectionRange.Start, selectionRange.Start), requestId);
            var request = new WordQuickCiteRequest
            {
                SessionId = _service.EnsureSessionId(doc),
                ExistingInstruction = existingInstruction,
                ItemIds = command.ItemIds ?? new List<string>(),
            };
            Task.Run(() =>
            {
                var response = _bridge.QuickCite(request);
                if (response == null || !response.Ok || string.IsNullOrEmpty(response.Instruction))
                {
                    string error = response != null && !string.IsNullOrEmpty(response.Error) ? response.Error : "无法连接 Folio。请先启动 Folio。";
                    _ui.Post(() =>
                    {
                        _service.DeleteBookmark(doc, bookmark);
                        Complete(command.Id, false, error);
                    });
                    return;
                }
                _ui.Post(() =>
                {
                    string error;
                    if (!_service.ApplyCitationAtBookmark(doc, bookmark, response.Instruction, out error))
                    {
                        Complete(command.Id, false, error);
                        return;
                    }
                    SyncDocument(doc, (ok, err) => Complete(command.Id, ok, err));
                });
            });
        }

        Word.Document FindDocumentWithBookmark(string bookmark)
        {
            foreach (var doc in _service.OpenDocuments())
            {
                try { if (doc.Bookmarks.Exists(bookmark)) return doc; } catch { }
            }
            return null;
        }

        void Complete(string commandId, bool ok, string error)
        {
            if (string.IsNullOrEmpty(commandId)) return;
            var result = new WordCommandResult { Id = commandId, Ok = ok, Error = error };
            Task.Run(() => _bridge.PostResult(result));
        }
    }
}
