using Folio.Core;
using Folio.Core.Citation;
using Folio.Core.Word;

namespace Folio.App;

/// <summary>
/// The app's state and actions, shared by every view (the macOS AppModel). The snapshot is rebuilt after every change —
/// ours, or another process's (folio-cli used by AI agents), noticed through SQLite's data_version.
/// </summary>
public sealed partial class AppModel : IImportUi
{
    readonly UiQueue _ui;
    readonly System.Windows.Forms.Timer _externalChanges;
    long _dataVersion = -1;
    bool _refreshQueued, _building, _buildAgain;
    long _changes;
    readonly object _refreshLock = new();
    Microsoft.Data.Sqlite.SqliteConnection? _watcher;

    public AppSettings Settings { get; } = AppSettings.Shared;
    public Library Library { get; private set; } = null!;
    public LibrarySnapshot Snapshot { get; private set; } = LibrarySnapshot.Empty;
    public Importer Importer { get; }
    public ToastCenter Toasts { get; }
    public Updater Updater { get; }
    public ConnectorServer Connector { get; }
    public WordSessionStore WordSessions { get; } = new();
    public WordBridgeServer WordBridge { get; }
    public WordPickerCoordinator WordPicker { get; }
    public TranslationCoordinator Translations { get; }
    public JournalMetricsCoordinator JournalMetrics { get; }
    public OcrCoordinator Ocr { get; }
    readonly Lazy<CslRenderer> _csl = new(() => new CslRenderer());
    readonly object _cslLock = new();

    public ViewScope Scope { get; private set; } = ViewScope.All;
    public string SearchText { get; private set; } = "";
    public bool SearchWholeLibrary { get; set; }
    IReadOnlySet<string>? _fulltextMatches;
    public List<string> Rows { get; private set; } = [];
    public IReadOnlyList<string> SelectedItemIds { get; private set; } = [];
    public Dictionary<string, int> Counts { get; private set; } = [];

    /// <summary>Raised on the UI thread after the snapshot or the rows changed.</summary>
    public event Action? SnapshotChanged;
    public event Action? RowsChanged;
    public event Action? SelectionChanged;
    public event Action<string>? RevealRequested;

    /// <summary>The library changed in a way that moved the folder the reader serves files from.</summary>
    public event Action? LibraryOpened;

    /// <summary>Opening papers in the reader is the window's job.</summary>
    /// <summary>A file to show in a reader tab, at a page (1-based), with words to find there (a citation).</summary>
    public event Action<FileRecord, int?, string?>? OpenInReaderRequested;

    public AppModel(UiQueue ui)
    {
        _ui = ui;
        Settings.AddVenueColumnOnce();
        Toasts = new ToastCenter(ui);
        Importer = new Importer(() => Library, Settings, this);
        Updater = new Updater(this);
        Connector = new ConnectorServer(this);
        WordBridge = new WordBridgeServer(this);
        WordPicker = new WordPickerCoordinator(this);
        Translations = new TranslationCoordinator(this);
        JournalMetrics = new JournalMetricsCoordinator(this);
        Ocr = new OcrCoordinator(this);
        Folio.Core.Translate.Engine.ImageText.Platform = ImageTextServices.Create();
        _externalChanges = new System.Windows.Forms.Timer { Interval = 1500 };
        _externalChanges.Tick += (_, _) => CheckExternalChanges();
    }

    /// <summary>Why the chosen library could not be opened at launch, to tell the user once the window is up.</summary>
    public string? StartupProblem { get; private set; }

    public void Start()
    {
        try { OpenLibrary(Settings.LibraryPath); }
        catch (Exception e)
        {
            // A library on a drive that is gone, or a damaged one: Folio still starts, and says so. The setting stays, for when
            // the drive comes back.
            CrashLog.Write(e);
            StartupProblem = Loc.S("无法打开文献库：%@", $"{Settings.LibraryPath}\n{e.Message}");
            OpenLibrary(AppSettings.FallbackLibrary);
        }
        Importer.RetrievalChanged += () => _ui.TryEnqueue(() => SnapshotChanged?.Invoke());
        _externalChanges.Start();
        if (Settings.BrowserConnectorEnabled) Connector.Start();
        if (Settings.WordIntegrationEnabled) WordBridge.Start();
        Updater.StartAutomaticChecks();
        // Warm citeproc up so the first copy is instant.
        Task.Run(() => { lock (_cslLock) _ = _csl.Value; }).Fire();
    }

    void OpenLibrary(string path)
    {
        // A library that cannot be opened leaves the current one in place.
        var library = new Library(path);
        _watcher?.Dispose();
        _watcher = null;
        Library?.Dispose();
        Library = library;
        try { _watcher = library.Database.OpenWatcher(); } catch (Exception e) { CrashLog.Write(e); }
        Library.Changed += QueueRefresh;
        LibraryOpened?.Invoke();
        RefreshNow();
        Importer.LibraryDidLoad(Snapshot);
    }

    /// <summary>Raised before the library's folder or database goes away: readers close their files.</summary>
    public event Action? LibraryWillChange;

    /// <summary>Closes the papers and documents that are open (a package's files may replace theirs).</summary>
    public void CloseDocuments() => LibraryWillChange?.Invoke();

    /// <summary>Moves the whole library folder into another folder and reopens it there (Settings ▸ 文献库).</summary>
    public async Task RelocateLibrary(string newParent)
    {
        var old = Library.Root.TrimEnd(Path.DirectorySeparatorChar);
        var target = Path.Combine(newParent, Path.GetFileName(old));
        if (string.Equals(Path.GetFullPath(target), Path.GetFullPath(old), StringComparison.OrdinalIgnoreCase)) return;
        if (Directory.Exists(target) && Directory.EnumerateFileSystemEntries(target).Any())
            throw new IOException(Loc.S("目标位置已有同名文件夹"));
        if (Path.GetFullPath(target).StartsWith(Path.GetFullPath(old) + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
            throw new IOException(Loc.S("不能把文献库移到它自己里面"));
        LibraryWillChange?.Invoke();
        _watcher?.Dispose();
        _watcher = null;
        Library.Dispose();
        Microsoft.Data.Sqlite.SqliteConnection.ClearAllPools();
        try
        {
            await Task.Run(() =>
            {
                if (Directory.Exists(target)) Directory.Delete(target);
                if (string.Equals(Path.GetPathRoot(old), Path.GetPathRoot(target), StringComparison.OrdinalIgnoreCase)) Directory.Move(old, target);
                else
                {
                    // Directory.Move cannot cross drives: copy everything first, so a failure leaves the original whole.
                    try { CopyDirectory(old, target); }
                    catch { try { Directory.Delete(target, true); } catch { } throw; }
                    Directory.Delete(old, true);
                }
            });
            Settings.LibraryPath = target;
            OpenLibrary(target);
        }
        catch
        {
            OpenLibrary(old);
            throw;
        }
    }

    static void CopyDirectory(string from, string to)
    {
        Directory.CreateDirectory(to);
        foreach (var file in Directory.GetFiles(from)) File.Copy(file, Path.Combine(to, Path.GetFileName(file)));
        foreach (var dir in Directory.GetDirectories(from)) CopyDirectory(dir, Path.Combine(to, Path.GetFileName(dir)));
    }

    public void SwitchLibrary(string path)
    {
        LibraryWillChange?.Invoke();
        OpenLibrary(path);
        Settings.LibraryPath = path;
    }

    // MARK: Snapshot

    /// <summary>Rebuilds the snapshot off the UI thread; changes arriving meanwhile start one more round afterwards.</summary>
    void QueueRefresh()
    {
        Interlocked.Increment(ref _changes);
        lock (_refreshLock)
        {
            if (_refreshQueued) return;
            _refreshQueued = true;
        }
        _ui.TryEnqueue(() => BuildSnapshot().Fire());
    }

    async Task BuildSnapshot()
    {
        var library = Library;
        lock (_refreshLock) _refreshQueued = false;
        if (_building) { _buildAgain = true; return; }
        _building = true;
        try
        {
            while (true)
            {
                _buildAgain = false;
                long changes = Interlocked.Read(ref _changes);
                long version = WatchedVersion();
                var includeSubgroups = Settings.IncludeSubgroupItems;
                var (snapshot, counts) = await Task.Run(() =>
                {
                    var built = library.Snapshot();
                    return (built, SidebarCounts.Compute(built, includeSubgroups));
                });
                if (library != Library) return;
                Apply(snapshot, counts, version, latest: changes == Interlocked.Read(ref _changes));
                if (!_buildAgain && changes == Interlocked.Read(ref _changes)) return;
            }
        }
        catch (Exception e) when (e is not OutOfMemoryException) { CrashLog.Write(e); }
        finally { _building = false; }
    }

    void Apply(LibrarySnapshot snapshot, Dictionary<string, int> counts, long version, bool latest)
    {
        Snapshot = snapshot;
        Counts = counts;
        _dataVersion = version;
        // A group or tag made a moment ago may not be in an older snapshot.
        if (latest && Scope is ViewScope.GroupScope g && !Snapshot.GroupsById.ContainsKey(g.Id)) Scope = ViewScope.All;
        if (latest && Scope is ViewScope.TagScope t && !Snapshot.TagsById.ContainsKey(t.Id)) Scope = ViewScope.All;
        ResolveRows();
        SnapshotChanged?.Invoke();
    }

    /// <summary>First load, on the spot: the window needs it.</summary>
    void RefreshNow()
    {
        var snapshot = Library.Snapshot();
        Apply(snapshot, SidebarCounts.Compute(snapshot, Settings.IncludeSubgroupItems), WatchedVersion(), latest: true);
    }

    long WatchedVersion()
    {
        try { return _watcher != null ? Library.Database.DataVersion(_watcher) : -1; }
        catch (Exception e) when (e is Microsoft.Data.Sqlite.SqliteException or InvalidOperationException) { return -1; }
    }

    /// <summary>folio-cli and other processes writing to the library.</summary>
    void CheckExternalChanges()
    {
        long version = WatchedVersion();
        if (version != -1 && version != _dataVersion) QueueRefresh();
    }

    /// <summary>Reading positions change all the time while scrolling and show nowhere in the library: they refresh nothing.</summary>
    public void SaveReadingState(ReadingState state, bool viewed = true)
    {
        // A tab opened behind others settles at its place without being looked at: that is not reading it.
        if (!viewed)
        {
            if (Library.ReadingState(state.FileId) is not { } known) return;
            state = state with { DateModified = known.DateModified };
        }
        CheckExternalChanges();
        bool current = WatchedVersion() == _dataVersion;
        Perform(() => Library.SaveReadingState(Library.KeepingSeenPages(state)));
        if (current) _dataVersion = WatchedVersion();
        // Another paper than the one read last: 最近阅读 changes.
        if (viewed && Snapshot.Files.TryGetValue(state.FileId, out var file) && (Reading.Count == 0 || Reading.MaxBy(p => p.Value.LastRead).Key != file.ItemId)) ReloadReadingProgress();
    }

    /// <summary>The paper came to the front: read now, at the place it was left.</summary>
    public void NoteViewed(string fileId)
    {
        if (Library.ReadingState(fileId) is { } known) SaveReadingState(known with { DateModified = DateTime.UtcNow });
    }

    /// <summary>How far each paper has been read (READ-01). Apart from the snapshot, so that scrolling never reloads the list.</summary>
    public Dictionary<string, ReadingProgress> Reading { get; private set; } = [];
    public event Action? ReadingProgressChanged;
    int _readingFiles = -1;

    public void ReloadReadingProgress()
    {
        _readingFiles = Snapshot.Files.Count;
        var before = ReadingOrder();
        try { Reading = Library.ReadingProgress(); } catch { return; }
        ReadingProgressChanged?.Invoke();
        // 最近阅读 and 在读 follow what is read; turning pages in the same paper changes neither.
        if (Scope is ViewScope.RecentScope or ViewScope.StatusScope { Status: ReadStatus.Reading } && !before.SequenceEqual(ReadingOrder())) ResolveRows();
        FillInPageCounts();
    }

    List<string> ReadingOrder() => Reading.OrderByDescending(p => p.Value.LastRead).Select(p => p.Key).ToList();

    bool _filledIn;

    /// <summary>Papers last read by a version that did not note how many pages they have: looked up once, in the background.</summary>
    void FillInPageCounts()
    {
        if (_filledIn || Snapshot.Files.Count == 0) return;
        _filledIn = true;
        var library = Library;
        var paths = Snapshot.Files.Values.Where(f => f.IsPdf).ToDictionary(f => f.Id, library.FilePath);
        Task.Run(() =>
        {
            var counts = new List<(string Id, int Count)>();
            try
            {
                foreach (var id in library.FilesWithoutPageCount())
                    try
                    {
                        if (!paths.TryGetValue(id, out var path)) continue;
                        using var pdf = UglyToad.PdfPig.PdfDocument.Open(path);
                        if (pdf.NumberOfPages > 0) counts.Add((id, pdf.NumberOfPages));
                    }
                    catch { }
            }
            catch { return; }
            if (counts.Count == 0) return;
            _ui.TryEnqueue(() =>
            {
                if (library != Library) return;
                CheckExternalChanges();
                bool current = WatchedVersion() == _dataVersion;
                foreach (var (id, count) in counts) Perform(() => library.SetPageCount(count, id));
                if (current) _dataVersion = WatchedVersion();
                ReloadReadingProgress();
            });
        });
    }

    /// <summary>A page (and the one beside it) was on screen for a moment; returns the share of the paper seen by now.</summary>
    public object NoteSeenPages(string fileId, int page, int pages, bool two)
    {
        if (pages <= 0 || !Snapshot.Files.TryGetValue(fileId, out var file)) return new { atEnd = false };
        var known = Library.ReadingState(fileId) ?? new ReadingState(fileId, page, 0, 0, 1, true, 1, DateTime.UtcNow, pages, "");
        var seen = new SeenPages(pages, known.PageCount is { } n && n != pages ? "" : known.SeenPages, known.PageIndex);
        seen.Add(page);
        if (two) seen.Add(page + 1);
        if (seen.Stored != known.SeenPages || known.PageCount != pages)
        {
            CheckExternalChanges();
            bool current = WatchedVersion() == _dataVersion;
            Perform(() => Library.SaveReadingState(known with { PageCount = pages, SeenPages = seen.Stored, DateModified = DateTime.UtcNow }));
            if (current) _dataVersion = WatchedVersion();
            ReloadReadingProgress();
        }
        return new { atEnd = seen.Reached == pages - 1 };
    }

    /// <summary>Everything again: a setting changed what the counts and rows mean.</summary>
    public void Refresh() => QueueRefresh();

    public void ResolveRows()
    {
        if (_readingFiles != Snapshot.Files.Count) ReloadReadingProgress();
        var query = new ViewQuery(Scope, SearchText, SearchWholeLibrary, _fulltextMatches, Settings.IncludeSubgroupItems, Snapshot.Sort(Scope))
        {
            LastRead = Scope is ViewScope.StatusScope { Status: ReadStatus.Reading } or ViewScope.RecentScope ? Reading.ToDictionary(p => p.Key, p => p.Value.LastRead) : null,
            WordItemIds = Scope is ViewScope.WordScope word ? WordSessions.For(word.SessionId)?.Items.OrderBy(i => i.Order).Select(i => i.ItemId).ToList() : null,
        };
        Rows = ViewResolver.Rows(query, Snapshot);
        RowsChanged?.Invoke();
    }

    /// <summary>A Word document opened, changed or closed: its temporary collection follows, and closes with it.</summary>
    public void WordSessionsChanged()
    {
        if (Scope is not ViewScope.WordScope word) return;
        if (WordSessions.For(word.SessionId) == null) Scope = ViewScope.All;
        ResolveRows();
    }

    public void SelectScope(ViewScope scope)
    {
        if (scope == Scope) return;
        Scope = scope;
        ResolveRows();
    }

    /// <summary>"包含 PDF 全文" in the search bar.</summary>
    public bool IncludeFulltext { get; private set; }

    public void SetFulltextSearch(bool on)
    {
        IncludeFulltext = on;
        Search(SearchText);
    }

    public void Search(string text)
    {
        SearchText = text;
        _fulltextMatches = null;
        ResolveRows();
        if (!IncludeFulltext || text.Trim().Length < 2) return;
        var library = Library;
        Task.Run(() =>
        {
            IReadOnlySet<string> ids;
            try { ids = library.FulltextItemIds(text); }
            catch (Exception e) { CrashLog.Write(e); return; }
            _ui.TryEnqueue(() =>
            {
                if (SearchText != text) return;
                _fulltextMatches = ids;
                ResolveRows();
            });
        }).Fire();
    }

    public void SetSelection(IReadOnlyList<string> ids)
    {
        SelectedItemIds = ids;
        SelectionChanged?.Invoke();
    }


    public void Sort(SortColumn? column, bool ascending)
    {
        Perform(() => Library.SetSort(new SortState(column, ascending), Scope));
    }

    // MARK: Actions

    /// <summary>Runs a library change, reporting failures as a toast.</summary>
    public void Perform(Action change)
    {
        try { change(); }
        catch (Exception e) { Toasts.Show(e.Message, "warning"); }
    }

    public void OpenItem(string itemId, int? page = null, string? quote = null)
    {
        if (!Snapshot.Items.TryGetValue(itemId, out var item)) return;
        var files = Snapshot.FilesOf(itemId);
        var file = files.FirstOrDefault(f => f.Id == item.DefaultFileId) ?? files.FirstOrDefault(f => f.IsPdf) ?? files.FirstOrDefault();
        if (file == null)
        {
            if (item.Url is { Length: > 0 } url) Shell.OpenUrl(url);
            else Toasts.Show(Loc.S("该条目没有附件"), "info");
            return;
        }
        OpenFile(file, page, quote);
    }

    public void OpenFile(FileRecord file, int? page = null, string? quote = null)
    {
        var path = Library.FilePath(file);
        if (!File.Exists(path))
        {
            Toasts.Show(Loc.S("找不到文件「%@」", file.FileName), "warning");
            return;
        }
        // After the reader is up: the paper should appear first.
        if (Settings.MarkReadingOnOpen && Snapshot.Items.TryGetValue(file.ItemId, out var item) && Snapshot.TracksReading(item) && item.ReadStatus == ReadStatus.Unread)
            _ui.TryEnqueue(() => Perform(() => Library.UpdateItem(item.Id, i => i.ReadStatus = ReadStatus.Reading)));
        // A Markdown document is written in Folio: it opens in a tab of its own, whatever opens PDFs (MD-01).
        if ((file.IsPdf && Settings.OpenWith == OpenWith.Folio) || file.IsMarkdown) OpenInReaderRequested?.Invoke(file, page, quote);
        else if (Settings.OpenWith == OpenWith.Custom && Settings.OpenWithAppPath is { Length: > 0 } app) Shell.OpenWith(app, path);
        else Shell.OpenPath(path);
    }

    public void Retrieve(IEnumerable<string> itemIds)
    {
        foreach (var id in itemIds) Importer.Retrieve(id, Snapshot);
    }

    public void TrashItems(IReadOnlyCollection<string> ids)
    {
        if (ids.Count == 0) return;
        Perform(() => Library.TrashItems(ids));
        Toasts.Show(ids.Count == 1 ? Loc.S("已移到回收站") : Loc.S("已将 %lld 项移到回收站", ids.Count), "delete",
                    Loc.S("撤销"), () => Perform(() => Library.RestoreItems(ids)));
    }

    public void RestoreItems(IReadOnlyCollection<string> ids) => Perform(() => Library.RestoreItems(ids));

    public void Reveal(string itemId)
    {
        if (Snapshot.Items.TryGetValue(itemId, out var item) && item.IsTrashed) SelectScope(ViewScope.Trash);
        else if (!Rows.Contains(itemId)) { SearchText = ""; _fulltextMatches = null; SelectScope(ViewScope.All); ResolveRows(); }
        RevealRequested?.Invoke(itemId);
    }

    /// <summary>在文献库中显示: the library's list shows the item where it is filed — the group now shown when the item is
    /// in it, else its first group in the sidebar's order, else 未分组 (the trash for a deleted item) — with no search
    /// narrowing the list, and the item selected and scrolled to (as on macOS).</summary>
    public void RevealInLibrary(string itemId)
    {
        if (!Snapshot.Items.TryGetValue(itemId, out var item)) return;
        var groups = Snapshot.ItemGroups.GetValueOrDefault(itemId) ?? [];
        SearchText = "";
        _fulltextMatches = null;
        if (item.IsTrashed) Scope = ViewScope.Trash;
        else if (!(Scope is ViewScope.GroupScope current && groups.Contains(current.Id)))
            Scope = Snapshot.GroupsForMenus().Select(g => g.Group.Id).FirstOrDefault(groups.Contains) is { } first ? ViewScope.Group(first) : ViewScope.Unfiled;
        ResolveRows();
        RevealRequested?.Invoke(itemId);
    }

    /// <summary>folio://select?item=… (browser extension, AI agents).</summary>
    public void OpenLink(string link)
    {
        if (!Uri.TryCreate(link, UriKind.Absolute, out var uri)) return;
        var query = System.Web.HttpUtility.ParseQueryString(uri.Query);
        if (uri.Host is "select" or "item" && query["item"] is { } id) Reveal(id);
        else if (uri.Host == "open" && query["item"] is { } open) OpenItem(open, int.TryParse(query["page"], out var page) ? page : null, query["quote"]);
    }

    // MARK: Citations

    public List<CitationEntry> Entries(IEnumerable<string> itemIds) => itemIds
        .Select(id => Snapshot.Items.GetValueOrDefault(id)).OfType<Item>().Where(i => i.Kind == ItemKind.Regular)
        .Select(i => new CitationEntry(i.Id, i.CitationKey ?? CitationKeyGenerator.BaseKey(i.Metadata), i.Metadata)).ToList();

    public CitationOutput Cite(IEnumerable<string> itemIds, CitationStyle style)
    {
        var entries = Entries(itemIds);
        lock (_cslLock) return _csl.Value.Render(entries, style);
    }

    public (List<string> Each, string Combined) InText(IEnumerable<string> itemIds, CitationStyle style)
    {
        var entries = Entries(itemIds);
        lock (_cslLock) return _csl.Value.InTextCitations(entries, style);
    }

    public CitationStyle DefaultStyle => CitationStyles.Named(Settings.CitationStyle) ?? CitationStyle.Gbt7714;

    // MARK: Word add-in

    /// <summary>One regular item as a citation entry, for the Word add-in's picker and quick citation.</summary>
    public CitationEntry? Entry(string id) =>
        Snapshot.Items.GetValueOrDefault(id) is { Kind: ItemKind.Regular } item
            ? new CitationEntry(item.Id, item.CitationKey ?? CitationKeyGenerator.BaseKey(item.Metadata), item.Metadata)
            : null;

    /// <summary>Formats a Word document's fields for the add-in and keeps the session store up to date.</summary>
    public WordSyncResponse SyncWord(WordSyncRequest request)
    {
        var snapshot = Snapshot;
        CitationEntry? Resolve(string id) =>
            snapshot.Items.GetValueOrDefault(id) is { Kind: ItemKind.Regular } item
                ? new CitationEntry(item.Id, item.CitationKey ?? CitationKeyGenerator.BaseKey(item.Metadata), item.Metadata)
                : null;
        WordSyncResponse response;
        lock (_cslLock) response = WordDocumentSync.Format(request, _csl.Value, Resolve, DefaultStyle);
        if (!string.IsNullOrEmpty(response.SessionId))
        {
            WordSessions.Upsert(response.SessionId, response.DocumentName, response.Style, response.Items);
            WordSessions.SetActive(response.SessionId);
        }
        return response;
    }

    public WordQuickCiteResponse QuickCiteWord(WordQuickCiteRequest request)
    {
        var snapshot = Snapshot;
        CitationEntry? Resolve(string id) =>
            snapshot.Items.GetValueOrDefault(id) is { Kind: ItemKind.Regular } item
                ? new CitationEntry(item.Id, item.CitationKey ?? CitationKeyGenerator.BaseKey(item.Metadata), item.Metadata)
                : null;
        return WordDocumentSync.BuildQuickCite(request, Resolve);
    }

    // MARK: IImportUi

    void IImportUi.Toast(string message, string icon, string? actionTitle, Action? action) => Toasts.Show(message, icon, actionTitle, action);

    void IImportUi.PdfImported(string itemId) => _ui.TryEnqueue(() =>
    {
        Ocr.RecognizeIfScanned(itemId);
        Translations.TranslateNewPaper(itemId);
    });

    void IImportUi.FileAttached(string fileId) => _ui.TryEnqueue(() => Ocr.RecognizeIfScannedFile(fileId));

    Task<bool> IImportUi.AskRestore(string title) =>
        AskOnUi(() => Dialogs.Confirm(Loc.S("「%@」在回收站中", title), Loc.S("要将它恢复到文献库吗？"), Loc.S("恢复"), Loc.S("取消")));

    Task<bool> IImportUi.AskAttachDuplicate(string title) =>
        AskOnUi(() => Dialogs.Confirm(Loc.S("文献库中已有「%@」", title), Loc.S("可以把这个文件作为附件添加到该条目，或者放弃它。"), Loc.S("作为附件添加到该条目"), Loc.S("放弃")));

    /// <summary>The importer asks from its background lookups, and a dialog can only live on the UI thread.</summary>
    Task<bool> AskOnUi(Func<Task<bool>> ask)
    {
        if (_ui.HasThreadAccess) return ask();
        var answer = new TaskCompletionSource<bool>();
        _ui.TryEnqueue(async () =>
        {
            try { answer.SetResult(await ask()); }
            catch (Exception e) { answer.SetException(e); }
        });
        return answer.Task;
    }

    public void RunOnUi(Action action) => _ui.TryEnqueue(() => action());
}
