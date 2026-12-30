using Folio.Core.Retrieval;

namespace Folio.Core;

/// <summary>What the importer needs from the interface: messages and the two duplicate questions.</summary>
public interface IImportUi
{
    void Toast(string message, string icon = "info", string? actionTitle = null, Action? action = null);
    /// <summary>The file is in the trash: restore it?</summary>
    Task<bool> AskRestore(string title);
    /// <summary>A retrieved PDF is a paper already in the library: attach it there (true) or discard it (false).</summary>
    Task<bool> AskAttachDuplicate(string title);
    /// <summary>A PDF was imported (a scan gets its text recognised, OCR-01).</summary>
    void PdfImported(string itemId) { }
    void FileAttached(string fileId) { }
}

/// <summary>
/// Imports files and retrieves their metadata in the background, as the macOS ImportCoordinator does: four lookups
/// at a time, network failures retried up to three times (and when the network comes back), full-text indexing,
/// and automatic purging of trash older than 30 days.
/// </summary>
public sealed class Importer
{
    public const int EngineRevision = 3;
    const int MaxConcurrent = 4;
    const int MaxNetworkRetries = 3;

    readonly Func<Library> _library;
    readonly AppSettings _settings;
    readonly IImportUi _ui;
    readonly object _lock = new();
    readonly Queue<string> _queue = new();
    readonly HashSet<string> _queued = [];
    int _running;
    readonly List<string> _failedNames = [];
    /// <summary>PDFs added as a paper's references whose metadata is not known yet: one that turns out to be a paper the library
    /// has is that paper, without asking (REF-02).</summary>
    readonly HashSet<string> _referenceImports = [];
    CancellationTokenSource? _failureToast;
    int _indexing;
    MetadataEngine? _engine;

    public Importer(Func<Library> library, AppSettings settings, IImportUi ui)
    {
        _library = library;
        _settings = settings;
        _ui = ui;
        settings.Changed += key => { if (key is "crossrefMailto" or "openAlexAPIKey" or "useZoteroRecognizer") _engine = null; };
        System.Net.NetworkInformation.NetworkChange.NetworkAvailabilityChanged += (_, e) => { if (e.IsAvailable) RetryNetworkFailures(); };
    }

    public MetadataEngine Engine => _engine ??= new MetadataEngine(new MetadataEngineConfiguration
    {
        Mailto = Text.NonEmpty(_settings.CrossrefMailto),
        OpenAlexApiKey = Text.NonEmpty(_settings.OpenAlexApiKey),
        UseZoteroRecognizer = _settings.UseZoteroRecognizer,
    });

    Library Library => _library();

    /// <summary>Picks up pending and retryable items of a freshly opened library.</summary>
    public void LibraryDidLoad(LibrarySnapshot snapshot)
    {
        bool retryFailed = _settings.MetadataEngineRevision < EngineRevision;
        _settings.MetadataEngineRevision = EngineRevision;
        foreach (var item in snapshot.Items.Values.Where(i => !i.IsTrashed && i.Kind == ItemKind.Standalone))
        {
            bool isPdf = snapshot.FilesOf(item.Id).FirstOrDefault()?.IsPdf ?? false;
            switch (item.MetadataState)
            {
                case MetadataState.Pending: Enqueue(item.Id); break;
                case MetadataState.NetworkFailed when item.RetryCount < MaxNetworkRetries: Enqueue(item.Id); break;
                case MetadataState.Failed when retryFailed && isPdf: Retrieve(item.Id, snapshot); break;
            }
        }
        IndexFulltext();
        PurgeTrashIfNeeded();
    }

    public void PurgeTrashIfNeeded()
    {
        if (!_settings.AutoPurgeTrash) return;
        _ = Task.Run(() => { try { Library.PurgeTrash(DateTime.UtcNow.AddDays(-30)); } catch { } });
    }

    public void RefreshChangedFiles() => Task.Run(() =>
    {
        try { if (Library.RefreshFingerprints().Count > 0) IndexFulltext(); } catch { }
    });

    // MARK: Importing

    /// <summary>Files go to groupId; a folder becomes a group in it (null: at the top level), at index among its groups. Returns the
    /// group the last folder became.</summary>
    public async Task<string?> ImportFiles(IEnumerable<string> paths, string? groupId, int? index = null)
    {
        var all = paths.ToList();
        var folders = all.Where(Directory.Exists).ToList();
        var files = all.Where(File.Exists).ToList();
        if (folders.Count == 0 && files.Count == 0)
        {
            _ui.Toast(Loc.S("没有找到可导入的文件"), "question");
            return null;
        }
        if (files.Count > 0) await Handle(await Task.Run(() => Library.ImportFiles(files, groupId)), groupId, null);
        string? made = null;
        foreach (var path in folders)
        {
            made = await ImportFolder(path, groupId, index) ?? made;
            index++;
        }
        return made;
    }

    async Task<string?> ImportFolder(string path, string? parentId, int? index)
    {
        var name = Path.GetFileName(Path.TrimEndingDirectorySeparator(path));
        if (await Task.Run(() => Core.ImportFolder.Scan(path)) is not { } folder)
        {
            _ui.Toast(Loc.S("「%@」中没有 PDF 或 Markdown 文件", name), "question");
            return null;
        }
        if (folder.FileCount > 20) _ui.Toast(Loc.S("正在导入「%@」（%lld 个文件）…", name, folder.FileCount), "folder");
        try
        {
            var (groupId, outcomes) = await Task.Run(() => Library.ImportFolder(folder, parentId, index));
            await Handle(outcomes, groupId ?? parentId, name);
            return groupId;
        }
        catch (Exception e)
        {
            _ui.Toast(Loc.S("无法导入「%@」：%@", name, e.Message), "warning");
            return null;
        }
    }

    /// <summary>folder: the name of the folder they were in; what came of them is said once, for all.</summary>
    async Task Handle(List<ImportOutcome> outcomes, string? groupId, string? folder)
    {
        foreach (var imported in outcomes.OfType<ImportOutcome.Imported>())
        {
            if (!imported.IsPdf) continue;
            if (_settings.AutoRetrieveOnImport) Enqueue(imported.ItemId);
            else Library.SetMetadataState(MetadataState.None, imported.ItemId);
            IndexFulltext();
            _ui.PdfImported(imported.ItemId);
        }
        if (folder != null) { await Summarize(outcomes, folder); return; }
        foreach (var outcome in outcomes)
        {
            switch (outcome)
            {
                case ImportOutcome.DuplicateFile d:
                    var title = Library.Item(d.ExistingItemId)?.Title ?? "";
                    if (d.AddedToGroup && groupId != null && Library.Snapshot().GroupsById.GetValueOrDefault(groupId) is { } g)
                        _ui.Toast(Loc.S("已有该文献，已加入「%@」", g.Name), "copy");
                    else _ui.Toast(Loc.S("已有该文献「%@」", title), "copy");
                    break;
                case ImportOutcome.DuplicateInTrash t:
                    if (await _ui.AskRestore(Library.Item(t.ExistingItemId)?.Title ?? "")) Library.RestoreItems([t.ExistingItemId]);
                    break;
                case ImportOutcome.Failed f:
                    _ui.Toast(Loc.S("无法添加「%@」：%@", Path.GetFileName(f.Path), f.Reason), "warning");
                    break;
            }
        }
    }

    async Task Summarize(List<ImportOutcome> outcomes, string folder)
    {
        int added = outcomes.Count(o => o is ImportOutcome.Imported), known = outcomes.Count(o => o is ImportOutcome.DuplicateFile), failed = outcomes.Count(o => o is ImportOutcome.Failed);
        var parts = new List<string> { Loc.S("已导入「%@」：%lld 个文件", folder, added) };
        if (known > 0) parts.Add(Loc.S("%lld 个已在文献库，已加入分组", known));
        if (failed > 0) parts.Add(Loc.S("%lld 个无法添加", failed));
        _ui.Toast(string.Join(Loc.S("，"), parts), failed > 0 ? "warning" : "folder");
        var trashed = outcomes.OfType<ImportOutcome.DuplicateInTrash>().Select(t => t.ExistingItemId).ToList();
        if (trashed.Count == 0) return;
        var first = Library.Item(trashed[0])?.Title ?? "";
        if (await _ui.AskRestore(trashed.Count > 1 ? Loc.S("%@ 等 %lld 篇", first, trashed.Count) : first)) Library.RestoreItems(trashed);
    }

    /// <summary>PDFs added as references of itemId (REF-02): papers of their own, linked to it. What the library has is linked only.
    /// Returns whether there are any to show.</summary>
    public async Task<bool> ImportReferences(IReadOnlyList<string> paths, string itemId, string? groupId)
    {
        var library = Library;
        var outcomes = await Task.Run(() => library.ImportFiles(paths, groupId));
        var added = outcomes.OfType<ImportOutcome.Imported>().Select(o => o.ItemId).ToList();
        var known = outcomes.OfType<ImportOutcome.DuplicateFile>().Select(o => o.ExistingItemId).ToList();
        var trashed = outcomes.OfType<ImportOutcome.DuplicateInTrash>().Select(o => o.ExistingItemId).ToList();
        int failed = outcomes.Count(o => o is ImportOutcome.Failed);
        lock (_lock) _referenceImports.UnionWith(added);
        library.Link(itemId, added.Concat(known), RelationKind.Reference);
        // Retrieval, OCR and the rest as for any import; what came of it is said here, once.
        await Handle(outcomes.Where(o => o is ImportOutcome.Imported).ToList(), groupId, null);
        known.RemoveAll(id => id == itemId);
        var parts = new List<string>();
        if (added.Count > 0 || known.Count == 0) parts.Add(Loc.S("已添加 %lld 篇参考文献", added.Count));
        if (known.Count > 0) parts.Add(Loc.S("%lld 篇已在文献库，已关联", known.Count));
        if (failed > 0) parts.Add(Loc.S("%lld 个无法添加", failed));
        if (added.Count + known.Count + failed > 0) _ui.Toast(string.Join(Loc.S("，"), parts), failed > 0 ? "warning" : "references");
        if (trashed.Count > 0)
        {
            var first = library.Item(trashed[0])?.Title ?? "";
            if (await _ui.AskRestore(trashed.Count > 1 ? Loc.S("%@ 等 %lld 篇", first, trashed.Count) : first))
            {
                library.RestoreItems(trashed);
                library.Link(itemId, trashed, RelationKind.Reference);
                return true;
            }
        }
        return added.Count + known.Count > 0;
    }

    public async Task AttachFiles(IEnumerable<string> paths, string itemId)
    {
        var outcomes = await Task.Run(() => Library.AddFiles(paths, itemId, _settings.AutoRenameFiles));
        var attached = outcomes.OfType<AddFileOutcome.Added>().ToArray();
        int added = attached.Length;
        foreach (var file in attached) _ui.FileAttached(file.FileId);
        if (outcomes.Any(o => o is AddFileOutcome.Duplicate)) _ui.Toast(Loc.S("已有该文献"), "copy");
        else if (added > 0) _ui.Toast(added == 1 ? Loc.S("已添加文件") : Loc.S("已添加 %lld 个文件", added), "attach");
        if (added > 0) IndexFulltext();
        foreach (var f in outcomes.OfType<AddFileOutcome.Failed>())
            _ui.Toast(Loc.S("无法添加「%@」：%@", Path.GetFileName(f.Path), f.Reason), "warning");
    }

    // MARK: Retrieval

    public void Retrieve(string itemId, LibrarySnapshot snapshot)
    {
        if (!snapshot.Items.TryGetValue(itemId, out var item)) return;
        if (item.Kind == ItemKind.Standalone)
        {
            Library.SetMetadataState(MetadataState.Pending, itemId);
            Enqueue(itemId);
        }
        else _ = RefreshRegularItem(item);
    }

    void Enqueue(string id)
    {
        lock (_lock)
        {
            if (!_queued.Add(id)) return;
            _queue.Enqueue(id);
        }
        RetrievalChanged?.Invoke();
        Pump();
    }

    void Pump()
    {
        while (true)
        {
            string id;
            lock (_lock)
            {
                if (_running >= MaxConcurrent || _queue.Count == 0) return;
                id = _queue.Dequeue();
                _running++;
            }
            _ = Task.Run(async () =>
            {
                try { await ResolveStandalone(id); }
                catch { }
                finally
                {
                    lock (_lock) { _running--; _queued.Remove(id); }
                    RetrievalChanged?.Invoke();
                    Pump();
                }
            });
        }
    }

    /// <summary>An item started or finished being looked up (any thread).</summary>
    public event Action? RetrievalChanged;

    public bool IsRetrieving(string id) { lock (_lock) return _queued.Contains(id); }

    async Task ResolveStandalone(string id)
    {
        var library = Library;
        var item = library.Item(id);
        if (item == null || item.Kind != ItemKind.Standalone || library.Files(id).FirstOrDefault() is not { } file) return;
        if (item.MetadataState != MetadataState.Pending) library.SetMetadataState(MetadataState.Pending, id);
        switch (await Engine.ResolvePdf(library.FilePath(file)))
        {
            case ResolveResult.Found found:
                await Apply(found.Metadata, id);
                break;
            case ResolveResult.NotFound:
                library.SetMetadataState(MetadataState.Failed, id);
                ReportFailure(item.Title);
                break;
            default:
                library.SetMetadataState(MetadataState.NetworkFailed, id, incrementRetry: true);
                // Slow or rate-limited services usually answer a little later.
                if (item.RetryCount == 0) ReportNetworkFailure(item.Title);
                ScheduleNetworkRetry(item.RetryCount);
                break;
        }
    }

    public async Task Apply(Metadata metadata, string standaloneId)
    {
        try
        {
            var outcome = Library.ApplyMetadata(metadata, standaloneId, _settings.AutoRenameFiles);
            bool asReference;
            lock (_lock) asReference = _referenceImports.Remove(standaloneId);
            if (outcome is ApplyOutcome.DuplicateItem known && asReference)
            {
                // Its PDF is kept where the paper had none.
                if (Library.Files(known.ExistingItemId).Any(f => f.IsPdf)) Library.DiscardStandalone(standaloneId, known.ExistingItemId);
                else Library.MergeStandalone(standaloneId, known.ExistingItemId, _settings.AutoRenameFiles);
            }
            else if (outcome is ApplyOutcome.DuplicateItem duplicate)
            {
                var title = Library.Item(duplicate.ExistingItemId)?.Title ?? metadata.Title;
                Library.SetMetadataState(MetadataState.None, standaloneId);
                if (await _ui.AskAttachDuplicate(title)) Library.MergeStandalone(standaloneId, duplicate.ExistingItemId, _settings.AutoRenameFiles);
                else Library.DiscardStandalone(standaloneId, duplicate.ExistingItemId);
            }
        }
        catch (Exception e)
        {
            _ui.Toast(Loc.S("无法创建条目：%@", e.Message), "warning");
        }
    }

    async Task RefreshRegularItem(Item item)
    {
        var identifier = item.Doi ?? item.ArxivId ?? item.Isbn;
        _ui.Toast(Loc.S("正在重新检索元数据…"), "refresh");
        ResolveResult result;
        if (!string.IsNullOrEmpty(identifier)) result = await Engine.Resolve(identifier);
        else
        {
            var best = (await Engine.Search(item.Title)).FirstOrDefault();
            result = best != null && TitleNormalizer.Similarity(best.Title, item.Title) >= 0.9 ? new ResolveResult.Found(best) : ResolveResult.Missing;
        }
        switch (result)
        {
            case ResolveResult.Found found:
                Library.UpdateMetadata(item.Id, found.Metadata, _settings.AutoRenameFiles);
                _ui.Toast(Loc.S("元数据已更新"), "check");
                break;
            case ResolveResult.NotFound:
                _ui.Toast(Loc.S("未检索到该条目的元数据"), "question");
                break;
            default:
                _ui.Toast(Loc.S("网络不可用，请稍后重试"), "offline");
                break;
        }
    }

    /// <summary>Failures arriving close together are reported in one message.</summary>
    void ReportFailure(string name)
    {
        CancellationTokenSource cts;
        lock (_lock)
        {
            _failedNames.Add(name);
            _failureToast?.Cancel();
            cts = _failureToast = new CancellationTokenSource();
        }
        _ = Task.Run(async () =>
        {
            try { await Task.Delay(1500, cts.Token); } catch { return; }
            List<string> names;
            lock (_lock) { names = [.. _failedNames]; _failedNames.Clear(); }
            _ui.Toast(names.Count == 1 ? Loc.S("未检索到「%@」的元数据，已保留为独立文件", names[0]) : Loc.S("%lld 个文件未检索到元数据，已保留为独立文件", names.Count), "question");
        });
    }

    void ReportNetworkFailure(string name) =>
        _ui.Toast(Loc.S("暂时连不上检索服务，稍后会自动重试「%@」", name), "offline");

    /// <summary>Tries again after 20 s, 1 min, 3 min…, while Folio runs, even if the network never "came back".</summary>
    void ScheduleNetworkRetry(int attempt)
    {
        var delay = TimeSpan.FromSeconds(Math.Min(600, 20 * Math.Pow(3, Math.Clamp(attempt, 0, 4))));
        _ = Task.Run(async () =>
        {
            await Task.Delay(delay);
            RetryNetworkFailures();
        });
    }

    void RetryNetworkFailures()
    {
        try
        {
            foreach (var item in Library.Snapshot().Items.Values)
                if (!item.IsTrashed && item.Kind == ItemKind.Standalone && item.MetadataState == MetadataState.NetworkFailed && item.RetryCount < MaxNetworkRetries)
                    Enqueue(item.Id);
        }
        catch { }
    }

    // MARK: Full-text index

    public void IndexFulltext()
    {
        if (Interlocked.Exchange(ref _indexing, 1) == 1) return;
        _ = Task.Run(() =>
        {
            try
            {
                var library = Library;
                while (true)
                {
                    var pending = library.FilesNeedingFulltext();
                    if (pending.Count == 0) break;
                    foreach (var batch in pending.Chunk(20))
                        library.SetFulltext(batch.Select(f => (f.Id, PdfText.FullText(library.FilePath(f)))).ToList());
                }
            }
            catch { }
            finally { Interlocked.Exchange(ref _indexing, 0); }
        });
    }
}
