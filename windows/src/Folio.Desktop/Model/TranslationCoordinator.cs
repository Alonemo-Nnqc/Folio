using Folio.Core;
using Folio.Core.Translate;
using Folio.Core.Translate.Services;

namespace Folio.App;

/// <summary>Queues whole-document translations, shows their progress in the list and files the results under their
/// items. The engine is built in: nothing to install. (The macOS TranslationCoordinator.)</summary>
public sealed class TranslationCoordinator(AppModel model)
{
    public sealed class JobState
    {
        public string FileId = "";
        public double? Fraction;
        public string Stage = "";
        public string? Preview;
        public List<string> Notices = [];
    }

    readonly Dictionary<string, JobState> _jobs = [];
    /// <summary>A paper waiting its turn, with the service and settings it was queued with (changing them in 设置 later
    /// does not change what a queued paper uses).</summary>
    sealed record Queued(string ItemId, string FileId, string ServiceId, Dictionary<string, string> Fields,
        TranslationOptions Options, string? ProfileName, TranslationCompletion? Completion);
    readonly List<Queued> _queue = [];
    bool _shuttingDown;
    sealed class Running(string itemId, string serviceId)
    {
        public string ItemId = itemId;
        public string ServiceId = serviceId;
        public volatile TranslationJob? Job;
        public volatile bool Cancelled;
        public CancellationTokenSource Preflight { get; } = new();
        public void Cancel()
        {
            Cancelled = true;
            Preflight.Cancel();
            Job?.Cancel();
        }
    }
    /// <summary>Translations running now, by item.</summary>
    readonly Dictionary<string, Running> _running = [];
    /// <summary>Papers of one service at the same time (设置 ▸ 翻译 ▸ 同一服务同时翻译): what a service's rate limits and a
    /// local model's or agent's machine can take.</summary>
    int PerService => Math.Clamp(model.Settings.TranslationParallelJobs, 1, 4);
    /// <summary>Papers at the same time across all services (设置 ▸ 翻译 ▸ 同时翻译总数): what this PC can lay out and
    /// typeset at once.</summary>
    int Total => Math.Max(PerService, Math.Clamp(model.Settings.TranslationParallelTotal, 1, 8));

    int RunningCount(string serviceId) => _running.Values.Count(r => r.ServiceId == serviceId);

    public SecretStore Secrets => SecretStore.Shared;

    /// <summary>A job started or ended (on the UI thread).</summary>
    public event Action? JobsChanged;
    /// <summary>A job's progress moved (item id; on the UI thread).</summary>
    public event Action<string>? ProgressChanged;

    public JobState? JobOf(string itemId) => _jobs.GetValueOrDefault(itemId);
    public IReadOnlyCollection<string> ActiveItemIds => _jobs.Keys;

    public static string LogsDirectory => Path.Combine(TranslationJob.SupportDirectory, "logs");

    /// <summary>The settings' options for a run of <paramref name="pages"/> (empty: all). Pages are never a setting: a
    /// range saved by an earlier version stays out of every later paper.</summary>
    public static TranslationOptions OptionsFor(TranslationOptions saved, string? pages)
    {
        var options = saved.Copy();
        options.Pages = string.IsNullOrWhiteSpace(pages) ? null : pages.Trim();
        return options;
    }

    /// <summary>Starts (or queues) a translation with the current settings, and the pages typed for this run.</summary>
    public async Task Start(IReadOnlyList<string> fileIds, string? pages = null)
    {
        if (fileIds.Count == 0) return;
        if (ConfigurationProblem(model.Settings.TranslationService) is { } problem)
        {
            if (await Dialogs.Confirm(Loc.S("翻译服务还没有配置好"), problem, Loc.S("打开设置"), Loc.S("取消")))
                App.OpenSettings("translation");
            return;
        }
        Enqueue(fileIds, pages, new TranslationCompletion(fileIds.Count > 1));
    }

    // MARK: New papers (设置 ▸ 翻译 ▸ 自动翻译新添加的论文)

    bool _toldNotConfigured;

    /// <summary>A paper just added (a PDF imported, saved from the browser, or downloaded for it): translated with the
    /// current settings when 自动翻译新添加的论文 is on and it has no translation yet. Waits for metadata retrieval, which
    /// may rename the file, and lets a scan be recognised first (the queue does that).</summary>
    public async void TranslateNewPaper(string itemId)
    {
        if (!model.Settings.AutoTranslateImports) return;
        // The new item, and its PDF, reach the snapshot a moment after they are added (a few seconds at most); then up to
        // a minute for retrieval to settle. A PDF the browser just attached to a saved item (whose metadata is already
        // there) was not in the snapshot yet, and the paper was passed over without a word: wait for the PDF too.
        for (int k = 0; k < 140; k++)
        {
            var snapshot = model.Snapshot;
            if (snapshot.Items.TryGetValue(itemId, out var item))
            {
                if (item.MetadataState != MetadataState.Pending && snapshot.FilesOf(itemId).Any(f => f.IsPdf)) break;
            }
            else if (k >= 20) return;
            await Task.Delay(500);
        }
        if (!model.Settings.AutoTranslateImports || _jobs.ContainsKey(itemId) || UntranslatedPdf(itemId, model.Snapshot) is not { } file) return;
        if (ConfigurationProblem(model.Settings.TranslationService) is { } problem)
        {
            // Said once, not at every import.
            if (!_toldNotConfigured)
            {
                _toldNotConfigured = true;
                model.Toasts.Show(Loc.S("没有自动翻译新论文：%@", problem), "warning");
            }
            return;
        }
        Enqueue([file.Id], null, null);
    }

    /// <summary>The paper's PDF to translate: an original (not a translation, not named like one) when the paper has no
    /// translation yet.</summary>
    public static FileRecord? UntranslatedPdf(string itemId, LibrarySnapshot snapshot)
    {
        var files = snapshot.FilesOf(itemId);
        if (files.Any(f => f.TranslationKind != null || f.TranslationOf != null)) return null;
        string[] marks = ["双语对照", "译文", ".dual", ".mono", "-dual", "-mono", "_dual", "_mono"];
        var originals = files.Where(f => f.IsPdf && !marks.Any(m => f.FileName.Contains(m, StringComparison.OrdinalIgnoreCase))).ToList();
        var defaultId = snapshot.Items.GetValueOrDefault(itemId)?.DefaultFileId;
        return originals.FirstOrDefault(f => f.Id == defaultId) ?? originals.FirstOrDefault();
    }

    public void Cancel(string itemId)
    {
        var waiting = _queue.FirstOrDefault(q => q.ItemId == itemId);
        _queue.RemoveAll(q => q.ItemId == itemId);
        if (_running.TryGetValue(itemId, out var running))
        {
            running.Cancel();
            if (running.Job == null) Remove(itemId);
        }
        else Remove(itemId);
        if (waiting != null) Finish(waiting);
    }

    public void CancelAll()
    {
        _shuttingDown = true;
        _queue.Clear();
        foreach (var running in _running.Values) running.Cancel();
    }

    /// <summary>What is missing before serviceId can run, in words for the user; null when ready.</summary>
    public string? ConfigurationProblem(string serviceId)
    {
        if (TranslationServiceCatalog.Service(serviceId) is not { } service) return Loc.S("请在设置中选择翻译服务。");
        var values = model.Settings.FieldsOf(serviceId);
        foreach (var field in service.RequiredFields)
        {
            var value = field.IsSecret ? Secrets.Get(serviceId, field.Option) : values.GetValueOrDefault(field.Option);
            if (string.IsNullOrWhiteSpace(value) && field.DefaultValue == null) return Loc.S("%@ 需要填写\"%@\"。", service.DisplayName, field.Title);
        }
        if (service.Backend is TranslationBackend.Agent agent)
        {
            var pathOption = service.Fields.FirstOrDefault(f => f.Option.EndsWith("-path"))?.Option;
            if (agent.Which.Locate(pathOption != null ? values.GetValueOrDefault(pathOption) : null) == null)
                return Loc.S("在这台电脑上找不到 %@。请先安装并登录 %@，或在设置中填写它的路径。", agent.Which.Command(), service.DisplayName);
        }
        return null;
    }

    void Remove(string itemId)
    {
        if (_jobs.Remove(itemId)) JobsChanged?.Invoke();
    }

    void Enqueue(IReadOnlyList<string> fileIds, string? pages, TranslationCompletion? completion)
    {
        if (_shuttingDown) return;
        var settings = model.Settings;
        var serviceId = settings.TranslationService;
        // Who translates and how, taken now: the settings may change while the paper waits or runs.
        var profileName = settings.SelectedTranslationProfiles.GetValueOrDefault(serviceId) is { } id ? settings.TranslationProfiles.FirstOrDefault(p => p.Id == id)?.Name : null;
        var admitted = false;
        foreach (var fileId in fileIds)
        {
            if (!model.Snapshot.Files.TryGetValue(fileId, out var file) || _jobs.ContainsKey(file.ItemId) || _running.ContainsKey(file.ItemId)) continue;
            completion?.Admit(file.ItemId);
            _queue.Add(new Queued(file.ItemId, fileId, serviceId, settings.FieldsOf(serviceId), OptionsFor(settings.TranslationOptions, pages), profileName, completion));
            _jobs[file.ItemId] = new JobState { FileId = fileId, Stage = Loc.S("等待翻译") };
            admitted = true;
        }
        if (admitted) JobsChanged?.Invoke();
        Pump();
    }

    void Finish(Queued next, TranslationCompletion.Result? result = null)
    {
        if (next.Completion?.Finish(next.ItemId, result) is { } summary && !_shuttingDown && model.Settings.TranslationCompletionNotifications)
            TranslationNotifications.Post(summary);
    }

    /// <summary>More papers may run at once now: starts the waiting ones.</summary>
    public void ParallelChanged() => Pump();

    /// <summary>Starts waiting papers, in the order they were queued, while there is room: in all (Total) and for their
    /// service (PerService). A paper whose service is busy waits without holding up papers for other services.</summary>
    void Pump()
    {
        while (TranslationScheduler.Next(_queue.Select(q => q.ServiceId).ToList(), _running.Values.Select(r => r.ServiceId).ToList(), PerService, Total) is { } index)
        {
            var next = _queue[index];
            _queue.RemoveAt(index);
            StartNext(next);
        }
        // What the waiting ones are waiting for.
        foreach (var waiting in _queue)
        {
            if (!_jobs.TryGetValue(waiting.ItemId, out var job)) continue;
            bool busy = RunningCount(waiting.ServiceId) >= PerService;
            var name = TranslationServiceCatalog.Service(waiting.ServiceId)?.DisplayName ?? waiting.ServiceId;
            var stage = busy ? Loc.S("等待翻译（%@ 已有 %lld 篇在翻译）", name, PerService) : Loc.S("等待翻译");
            if (job.Stage != stage)
            {
                job.Stage = stage;
                ProgressChanged?.Invoke(waiting.ItemId);
            }
        }
    }

    void StartNext(Queued next)
    {
        var (itemId, fileId, pages) = (next.ItemId, next.FileId, next.Options.Pages);
        if (!model.Snapshot.Files.ContainsKey(fileId))
        {
            Remove(itemId);
            Finish(next);
            return;
        }
        var serviceId = next.ServiceId;
        var fields = next.Fields;
        var provider = TranslationServiceCatalog.Service(serviceId) is { } svc ? TranslationNaming.Provider.Of(svc, fields, next.ProfileName) : new TranslationNaming.Provider(serviceId, null);
        var output = Path.Combine(TranslationJob.SupportDirectory, "output", Guid.NewGuid().ToString());
        var options = next.Options;
        _jobs[itemId] = new JobState { FileId = fileId, Stage = Loc.S("正在启动翻译") };
        ProgressChanged?.Invoke(itemId);
        var current = new Running(itemId, serviceId);
        _running[itemId] = current;
        var library = model.Library;
        RecognizeThenTranslate().Fire();

        // A scan has no text to translate: its text is recognised first (OCR-01), on the interface thread where OCR lives.
        async Task RecognizeThenTranslate()
        {
            TranslationCompletion.Result? result = null;
            try
            {
                var cancel = current.Preflight.Token;
                if (await model.Ocr.IsScanned(fileId) && !current.Cancelled)
                {
                    SetStage(Loc.S("正在识别扫描件文字"), null);
                    try { await model.Ocr.RecognizeAndWait(fileId, p => SetStage(Loc.S("正在识别扫描件文字"), p.Total > 0 ? (double)p.Done / p.Total : null), cancel); }
                    catch (PdfTextRecognizer.NothingToRecognize) { /* Auto-OCR completed since the scan check. */ }
                    SetStage(Loc.S("正在启动翻译"), null);
                }
                else if (!current.Cancelled && await model.Ocr.HasPagesWithoutText(fileId) && !current.Cancelled)
                {
                    SetStage(Loc.S("正在识别扫描页文字"), null);
                    await model.Ocr.RecognizeScannedPages(fileId, p => SetStage(Loc.S("正在识别扫描页文字"), p.Total > 0 ? (double)p.Done / p.Total : null), cancel);
                    SetStage(Loc.S("正在启动翻译"), null);
                }
                cancel.ThrowIfCancellationRequested();
                if (model.Library != library || library.File(fileId) is not { } live) throw new FileNotFoundException();
                var source = library.FilePath(live);
                var terminal = await Task.Run(async () =>
                {
                    Directory.CreateDirectory(output);
                    var request = new TranslationRequest
                    {
                        Input = source, OutputDirectory = output, ServiceId = serviceId, FieldValues = fields,
                        Secrets = TranslationServiceCatalog.Service(serviceId) is { } service ? Secrets.Secrets(service) : [], Options = options,
                    };
                    var job = new TranslationJob(request);
                    current.Job = job;
                    if (current.Cancelled) job.Cancel();
                    return await job.Run(e =>
                    {
                        if (e is not (TranslationEvent.Finished or TranslationEvent.Failed or TranslationEvent.Cancelled))
                            model.RunOnUi(() => HandleProgress(e, itemId));
                    });
                });
                if (model.Library != library) return;
                switch (terminal)
                {
                    case TranslationEvent.Finished finished when !current.Cancelled:
                        var notices = _jobs.GetValueOrDefault(itemId)?.Notices ?? [];
                        Remove(itemId);
                        result = await File(finished.Mono, finished.Dual, fileId, provider, options, notices);
                        break;
                    case TranslationEvent.Failed failed when !current.Cancelled:
                        Fail(itemId, fileId, pages, failed.Message, failed.LogPath).Fire();
                        break;
                    case TranslationEvent.Cancelled:
                        model.Toasts.Show(Loc.S("已取消翻译"), "close");
                        break;
                }
            }
            catch (Exception e)
            {
                if (!current.Cancelled) Fail(itemId, fileId, pages, e.Message, null).Fire();
            }
            finally
            {
                Remove(itemId);
                try { Directory.Delete(output, true); } catch { }
                _running.Remove(itemId);
                current.Preflight.Dispose();
                Finish(next, result);
                Pump();
            }
        }

        void SetStage(string stage, double? fraction)
        {
            if (!_jobs.TryGetValue(itemId, out var job)) return;
            job.Stage = stage;
            job.Fraction = fraction;
            ProgressChanged?.Invoke(itemId);
        }
    }

    void HandleProgress(TranslationEvent e, string itemId)
    {
        var job = _jobs.GetValueOrDefault(itemId);
        switch (e)
        {
            case TranslationEvent.Stage stage when job != null:
                job.Stage = stage.Text;
                ProgressChanged?.Invoke(itemId);
                break;
            case TranslationEvent.Progress progress when job != null:
                job.Fraction = progress.Value;
                if (job.Stage == Loc.S("正在启动翻译")) job.Stage = Loc.S("正在翻译");
                ProgressChanged?.Invoke(itemId);
                break;
            case TranslationEvent.Preview preview when job != null:
                job.Preview = preview.Path;
                ProgressChanged?.Invoke(itemId);
                break;
            case TranslationEvent.Notice notice when job != null:
                job.Notices.Add(notice.Text);
                break;
            case TranslationEvent.Problem problem:
            {
                // At once, with what the service said: the translation is not stuck, and the cause may be the user's to fix.
                var title = model.Snapshot.Items.TryGetValue(itemId, out var problemItem) ? problemItem.Title : "";
                model.Toasts.Show(Loc.S("「%@」：%@", title, problem.Text), "warning");
                break;
            }
        }
    }

    /// <summary>Copies the results into the library next to the original, named by language, provider and model.</summary>
    async Task<TranslationCompletion.Result?> File(string? mono, string? dual, string fileId, TranslationNaming.Provider provider, TranslationOptions options, List<string> notices)
    {
        if (!model.Snapshot.Files.TryGetValue(fileId, out var source)) return null;
        var @base = Path.GetFileNameWithoutExtension(source.FileName);
        var language = TranslationOptions.CommonLanguages.FirstOrDefault(l => l.Code == options.LangOut).Name ?? "";
        var existing = model.Snapshot.FilesOf(source.ItemId).Select(f => Path.GetFileNameWithoutExtension(f.FileName)).ToHashSet();
        string Name(TranslationNaming.Kind kind) => TranslationNaming.BaseName(@base, kind, language, provider, existing);
        var earlier = options.Duplicates == TranslationOptions.DuplicateHandling.replace
            ? model.Snapshot.Files.Values.Where(f => f.TranslationOf == fileId && f.TranslatedBy == provider.Label).Select(f => f.Id).ToList() : [];
        var added = new List<FileRecord>();
        try
        {
            var library = model.Library;
            string? monoName = mono != null ? Name(TranslationNaming.Kind.Mono) : null, dualName = dual != null ? Name(TranslationNaming.Kind.Dual) : null;
            // Hashing and copying large files: not on the UI thread.
            await Task.Run(() =>
            {
                if (mono != null) added.Add(library.AddTranslatedFile(mono, fileId, TranslationKind.Mono, monoName!, provider.Label));
                if (dual != null) added.Add(library.AddTranslatedFile(dual, fileId, TranslationKind.Dual, dualName!, provider.Label));
            });
        }
        catch (Exception e)
        {
            model.Toasts.Show(Loc.S("无法保存译文") + "：" + e.Message, "warning");
        }
        if (added.Count == 0) return null;
        if (earlier.Count > 0) model.Perform(() => model.Library.TrashFiles(earlier));
        model.Importer.IndexFulltext();
        var title = model.Snapshot.Items.TryGetValue(source.ItemId, out var item) ? item.Title : @base;
        var done = string.Join(" ", new[] { Loc.S("「%@」翻译完成", title) }.Concat(notices));
        var first = added[0];
        model.Toasts.Show(done, "translate", Loc.S("打开译文"), () =>
        {
            if (model.Snapshot.Files.TryGetValue(first.Id, out var f)) model.OpenFile(f);
        });
        return new TranslationCompletion.Result(source.ItemId, first.Id);
    }

    /// <summary>Says why a translation failed; 重试 runs it again as it was (the same pages).</summary>
    async Task Fail(string itemId, string fileId, string? pages, string message, string? log)
    {
        Remove(itemId);
        var title = model.Snapshot.Items.TryGetValue(itemId, out var item) ? item.Title : "";
        switch (await Dialogs.Choose(Loc.S("「%@」翻译失败", title), message, Loc.S("重试"), log != null ? Loc.S("查看日志") : "", Loc.S("取消")))
        {
            case ContentDialogResult.Primary: await Start([fileId], pages); break;
            case ContentDialogResult.Secondary when log != null: Shell.Reveal(log); break;
        }
    }
}
