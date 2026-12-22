using Folio.Core;

namespace Folio.App;

/// <summary>扫描件识别 (OCR-01) on Windows: the text of the pages without any is written into a copy (PdfTextRecognizer), which
/// replaces the file once it is checked. One file at a time, as on the Mac (OCRCoordinator.swift).</summary>
public sealed class OcrCoordinator(AppModel model)
{
    public sealed record Progress(int Done, int Total);

    readonly Dictionary<string, Progress> _jobs = [];
    readonly Queue<string> _queue = new();
    readonly Dictionary<string, CancellationTokenSource> _cancel = [];
    readonly Dictionary<string, (FileVersion Version, bool Result)> _scanned = [];
    sealed record Waiter(TaskCompletionSource Done, Action<Progress>? Report);
    readonly Dictionary<string, List<Waiter>> _waiters = [];
    /// <summary>Files the user asked to recognise: every page with a picture is read when none looks like a scan, and what went
    /// wrong is said. The others were queued by themselves after import.</summary>
    readonly HashSet<string> _asked = [];
    /// <summary>Files that have text, with a few scanned pages among it: only pages that turn out to be pages of text are taken.</summary>
    readonly HashSet<string> _mixed = [];
    readonly Dictionary<string, (FileVersion Version, bool Result)> _textless = [];
    Task? _worker;

    /// <summary>Raised on the UI thread when a job starts, moves on or ends.</summary>
    public event Action? Changed;
    /// <summary>A file's text was recognised and the file replaced: readers load it again.</summary>
    public event Action<string>? FileRecognized;

    public IReadOnlyDictionary<string, Progress> Jobs => _jobs;

    /// <summary>Whether the file is a scan without text (remembered per on-disk version, not the UI snapshot).</summary>
    public Task<bool> IsScanned(string fileId) => Detect(fileId, mixedPages: false);

    public Task<bool> HasPagesWithoutText(string fileId) => Detect(fileId, mixedPages: true);

    async Task<bool> Detect(string fileId, bool mixedPages)
    {
        var library = model.Library;
        var cache = mixedPages ? _textless : _scanned;
        for (int attempt = 0; attempt < 2; attempt++)
        {
            if (model.Library != library || library.File(fileId) is not { IsPdf: true } file) return false;
            var path = library.FilePath(file);
            if (FileVersion.Read(path) is not { } version) return false;
            if (cache.TryGetValue(fileId, out var entry) && entry.Version == version) return entry.Result;
            var result = await Task.Run(() => mixedPages ? ScannedPdf.HasPagesWithoutText(path) : ScannedPdf.IsScanned(path));
            if (model.Library != library || FileVersion.Read(path) != version) continue;
            cache[fileId] = (version, result);
            return result;
        }
        return false;
    }

    /// <summary>Translation of a mixed PDF can continue if a suspected scan was just a figure.</summary>
    public async Task RecognizeScannedPages(string fileId, Action<Progress>? progress = null, CancellationToken cancel = default)
    {
        var library = model.Library;
        if (library.File(fileId) is not { IsPdf: true } file || FileVersion.Read(library.FilePath(file)) is not { } version) return;
        if (!_jobs.ContainsKey(fileId)) _mixed.Add(fileId);
        try { await RecognizeAndWait(fileId, progress, cancel); }
        catch (PdfTextRecognizer.NothingFound) { _textless[fileId] = (version, false); }
        catch when (!cancel.IsCancellationRequested) { }
    }

    /// <summary>After import: the database already has the files, even if the UI is on a previous snapshot.</summary>
    public void RecognizeIfScanned(string itemId)
    {
        foreach (var file in model.Library.Files(itemId).Where(f => f.IsPdf)) RecognizeIfScannedFile(file.Id);
    }

    public void RecognizeIfScannedFile(string fileId) => CheckFile(fileId).Fire();

    async Task CheckFile(string fileId)
    {
        if (await IsScanned(fileId)) Recognize(fileId, asked: false);
    }

    public void Recognize(string fileId, bool asked = true)
    {
        if (asked) _asked.Add(fileId);
        if (_jobs.ContainsKey(fileId)) return;
        _jobs[fileId] = new Progress(0, 0);
        _queue.Enqueue(fileId);
        Changed?.Invoke();
        _worker ??= Run();
    }

    /// <summary>Recognises the file (or waits for it) and returns once it has been replaced.</summary>
    public async Task RecognizeAndWait(string fileId, Action<Progress>? progress = null, CancellationToken cancel = default)
    {
        cancel.ThrowIfCancellationRequested();
        var waiter = new Waiter(new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously), progress);
        (_waiters.TryGetValue(fileId, out var list) ? list : _waiters[fileId] = []).Add(waiter);
        if (_jobs.TryGetValue(fileId, out var current)) progress?.Invoke(current);
        Recognize(fileId, asked: false);
        try { await waiter.Done.Task.WaitAsync(cancel); }
        finally { if (_waiters.TryGetValue(fileId, out var waiters)) waiters.Remove(waiter); }
    }

    public void Cancel(string fileId)
    {
        if (_cancel.TryGetValue(fileId, out var cts)) cts.Cancel();
        else if (_jobs.Remove(fileId))
        {
            _asked.Remove(fileId);
            _mixed.Remove(fileId);
            Finish(fileId, new OperationCanceledException());
            Changed?.Invoke();
        }
    }

    void Finish(string fileId, Exception? error)
    {
        if (!_waiters.Remove(fileId, out var waiters)) return;
        foreach (var w in waiters) { if (error != null) w.Done.TrySetException(error); else w.Done.TrySetResult(); }
    }

    async Task Run()
    {
        // Let Recognize assign _worker before Run can complete, even if the file has already gone.
        await Task.Yield();
        try
        {
            while (_queue.Count > 0)
            {
                var fileId = _queue.Dequeue();
                if (_jobs.ContainsKey(fileId)) await RunOne(fileId);
            }
        }
        finally { _worker = null; }
    }

    async Task RunOne(string fileId)
    {
        var library = model.Library;
        using var cts = new CancellationTokenSource();
        _cancel[fileId] = cts;
        string? input = null, temp = null, name = null;
        try
        {
            if (library.File(fileId) is not { IsPdf: true } file || library.Item(file.ItemId)?.IsTrashed != false)
                throw new FileNotFoundException();
            name = file.FileName;
            var path = library.FilePath(file);
            var original = FileVersion.Read(path) ?? throw new FileNotFoundException();
            var prefix = Path.Combine(Path.GetDirectoryName(path)!, $".{Guid.NewGuid():N}.folio-ocr");
            input = prefix + "-source.pdf";
            temp = prefix + ".pdf";
            void Report(int done, int total) => App.Ui.TryEnqueue(() =>
            {
                if (_cancel.GetValueOrDefault(fileId) != cts) return;
                var p = new Progress(done, total);
                _jobs[fileId] = p;
                foreach (var waiter in _waiters.GetValueOrDefault(fileId) ?? []) waiter.Report?.Invoke(p);
                Changed?.Invoke();
            });
            bool force = _asked.Contains(fileId);
            bool onlyText = !force && _mixed.Contains(fileId);
            bool poorlyRead = false;
            await Task.Run(() =>
            {
                // Work from an immutable copy: metadata can rename the original while the OCR engine reads it.
                File.Copy(path, input);
                PdfTextRecognizer.Recognize(input, temp, force, onlyText, Report, out poorlyRead, cts.Token);
            }, cts.Token);
            await Api.WaitForReaderWrites(fileId, cts.Token);
            cts.Token.ThrowIfCancellationRequested();
            if (model.Library != library || library.File(fileId) is not { IsPdf: true } live || library.Item(live.ItemId)?.IsTrashed != false)
                throw new FileNotFoundException();
            var destination = library.FilePath(live);
            if (FileVersion.Read(destination) != original)
                throw new IOException(Loc.S("识别期间原文件已更改，已保留修改。请重新识别。"));
            Replace(destination, temp, Path.Combine(library.Root, ".ocr-backup"), fileId);
            _scanned.Remove(fileId);
            _textless.Remove(fileId);
            FileRecognized?.Invoke(fileId);
            model.Importer.RefreshChangedFiles();
            if (model.Settings.AutoRetrieveOnImport && library.Item(live.ItemId) is { Kind: ItemKind.Standalone } item && item.MetadataState != MetadataState.Pending)
                model.Importer.Retrieve(item.Id, model.Snapshot);
            bool quiet = _waiters.GetValueOrDefault(fileId)?.Count > 0;
            Finish(fileId, null);
            if (poorlyRead) model.Toasts.Show(Loc.S("「%@」是西文扫描件，但 Windows 只装了中文的文字识别，准确度较低。可在 Windows 设置 ▸ 时间和语言 ▸ 语言 中为英文安装“光学字符识别”，再从条目菜单选“识别文字（OCR）”重新识别。", live.FileName), "warning");
            else if (!quiet) model.Toasts.Show(Loc.S("已识别「%@」的文字", live.FileName), "checkmark");
        }
        catch (OperationCanceledException e) { Finish(fileId, e); }
        catch (Exception e)
        {
            bool quiet = _waiters.GetValueOrDefault(fileId)?.Count > 0;
            Finish(fileId, e);
            if (!quiet && name != null && (_asked.Contains(fileId) || e is not (PdfTextRecognizer.NothingFound or PdfTextRecognizer.NothingToRecognize)))
                model.Toasts.Show(Loc.S("无法识别「%@」的文字：%@", name, e.Message), "warning");
        }
        finally
        {
            if (input != null) TryDelete(input);
            if (temp != null) TryDelete(temp);
            _cancel.Remove(fileId);
            _asked.Remove(fileId);
            _mixed.Remove(fileId);
            _jobs.Remove(fileId);
            Changed?.Invoke();
        }
    }

    readonly record struct FileVersion(long Length, DateTime Modified, DateTime Created)
    {
        public static FileVersion? Read(string path)
        {
            try
            {
                var file = new FileInfo(path);
                return file.Exists ? new(file.Length, file.LastWriteTimeUtc, file.CreationTimeUtc) : null;
            }
            catch (IOException) { return null; }
            catch (UnauthorizedAccessException) { return null; }
        }
    }

    static void TryDelete(string path) { try { File.Delete(path); } catch { } }

    /// <summary>The original goes to the backup folder first, the new file takes its place, and the backup is removed once that worked.</summary>
    static void Replace(string path, string temp, string backupFolder, string name)
    {
        Directory.CreateDirectory(backupFolder);
        var backup = Path.Combine(backupFolder, name + ".pdf");
        File.Copy(path, backup, true);
        try { File.Move(temp, path, true); }
        catch
        {
            if (!File.Exists(path)) File.Copy(backup, path);
            throw;
        }
        TryDelete(backup);
        try { if (!Directory.EnumerateFileSystemEntries(backupFolder).Any()) Directory.Delete(backupFolder); } catch { }
    }
}
