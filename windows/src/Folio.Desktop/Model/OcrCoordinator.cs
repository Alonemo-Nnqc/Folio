using System.Runtime.InteropServices.WindowsRuntime;
using Folio.Core;
using Windows.Data.Pdf;
using Windows.Globalization;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage;
using Windows.Storage.Streams;
using OcrLine = Folio.Core.OcrLine;
using OcrWord = Folio.Core.OcrWord;

namespace Folio.App;

/// <summary>扫描件识别 (OCR-01) on Windows: the pages without text are rendered by Windows (Windows.Data.Pdf) and read by its
/// OCR (Windows.Media.Ocr, Chinese when its language pack is there, else the user's languages); the words become an
/// invisible text layer (Folio.Core OcrTextLayer) written into a copy, which replaces the file once it is checked. One file
/// at a time, as on the Mac (OCRCoordinator.swift).</summary>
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
        catch (NothingFound) { _textless[fileId] = (version, false); }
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
                RecognizeFile(input, temp, force, onlyText, Report, out poorlyRead, cts.Token);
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
            if (!quiet && name != null && (_asked.Contains(fileId) || e is not (NothingFound or NothingToRecognize)))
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

    /// <summary>The pages eligible for recognition did not yield any text.</summary>
    sealed class NothingFound(string message) : InvalidOperationException(message);
    internal sealed class NothingToRecognize() : InvalidOperationException(Loc.S("这个 PDF 的页面已经有文字。"));

    /// <summary>The engines to read with, the likeliest first: Chinese (which reads English too), then the user's languages,
    /// then the others Windows has. A page the first reads nothing on is tried with the next.</summary>
    static List<OcrEngine> Engines()
    {
        var engines = new List<OcrEngine>();
        void Add(OcrEngine? engine)
        {
            if (engine != null && !engines.Any(e => e.RecognizerLanguage.LanguageTag == engine.RecognizerLanguage.LanguageTag)) engines.Add(engine);
        }
        foreach (var tag in new[] { "zh-Hans-CN", "zh-Hans", "zh-CN" })
        {
            var language = new Language(tag);
            if (OcrEngine.IsLanguageSupported(language)) Add(OcrEngine.TryCreateFromLanguage(language));
        }
        Add(OcrEngine.TryCreateFromUserProfileLanguages());
        try { foreach (var language in OcrEngine.AvailableRecognizerLanguages) Add(OcrEngine.TryCreateFromLanguage(language)); } catch { }
        if (engines.Count == 0)
            throw new InvalidOperationException(Loc.S("Windows 没有可用的文字识别语言包。请在 设置 ▸ 时间和语言 ▸ 语言 中为中文或英文安装“光学字符识别”。"));
        return engines.Take(4).ToList();
    }

    static bool IsLatin(OcrEngine engine) => !new[] { "zh", "ja", "ko" }.Any(engine.RecognizerLanguage.LanguageTag.StartsWith);

    /// <summary>Writes temp: the PDF at path with text on the pages that had none.</summary>
    static void RecognizeFile(string path, string temp, bool force, bool onlyText, Action<int, int> progress, out bool poorlyRead, CancellationToken cancel)
    {
        poorlyRead = false;
        var pages = ScannedPdf.PagesNeedingOcr(path, force);
        if (pages.Count == 0) throw new NothingToRecognize();
        var engines = Engines();
        var storage = StorageFile.GetFileFromPathAsync(path).AsTask(cancel).GetAwaiter().GetResult();
        using var sourceStream = storage.OpenReadAsync().AsTask(cancel).GetAwaiter().GetResult();
        var pdf = PdfDocument.LoadFromStreamAsync(sourceStream).AsTask(cancel).GetAwaiter().GetResult();
        var layers = new Dictionary<int, OcrPageResult>();
        Exception? failure = null;
        int latin = 0;
        progress(0, pages.Count);
        for (int i = 0; i < pages.Count; i++)
        {
            cancel.ThrowIfCancellationRequested();
            // One page that cannot be read does not cost the rest of the document its text.
            try
            {
                // Asked for again: what was read before gives way.
                bool anew = force && ScannedPdf.CanBeReadAnew(path, pages[i]);
                var page = RecognizePage(engines, pdf, path, pages[i], anew, cancel);
                if (OcrQuality.Of(page.Lines) is { Letters: >= 200, IsLatin: true }) latin++;
                // (A drawing filling a page of a paper with text keeps its labels to itself.)
                if (!onlyText || ScannedPdf.IsPageOfText(page)) layers[pages[i]] = page;
            }
            catch (Exception e) when (e is not OperationCanceledException) { failure = e; }
            progress(i + 1, pages.Count);
        }
        if (layers.Values.Sum(l => l.Characters) == 0)
        {
            if (failure != null) throw failure;
            // Without the Chinese one, a Chinese scan comes back empty: said as what it is.
            throw new NothingFound(ImageTextServices.MissingOcr("zh") != null
                ? Loc.S("没有在页面上识别到文字。如果这是中文扫描件，请在 Windows 设置 ▸ 时间和语言 ▸ 语言 中为中文安装“光学字符识别”。")
                : Loc.S("没有在页面上识别到文字。"));
        }
        // Mostly Latin letters, and only the readers of other scripts to read them with: said once, after it is done.
        poorlyRead = latin * 2 > layers.Count && !engines.Any(IsLatin);
        File.Copy(path, temp, true);
        OcrTextLayer.Write(temp, layers);
        cancel.ThrowIfCancellationRequested();
        var written = StorageFile.GetFileFromPathAsync(temp).AsTask(cancel).GetAwaiter().GetResult();
        using var writtenStream = written.OpenReadAsync().AsTask(cancel).GetAwaiter().GetResult();
        var updated = PdfDocument.LoadFromStreamAsync(writtenStream).AsTask(cancel).GetAwaiter().GetResult();
        // Incremental writes only touch the recognised pages. Decrypting is a full rewrite, so check all pages then.
        var changed = layers.Where(e => e.Value.Characters > 0).Select(e => e.Key).ToArray();
        var pagesToCheck = ScannedPdf.IsEncrypted(path) ? Enumerable.Range(1, checked((int)pdf.PageCount)) : changed;
        if (updated.PageCount != pdf.PageCount || pagesToCheck.Any(n => !SameAppearance(pdf, updated, n, cancel)))
            throw new InvalidDataException(Loc.S("识别后的文件与原文件外观不一致，已保留原文件。"));
        using var check = UglyToad.PdfPig.PdfDocument.Open(temp);
        foreach (var n in changed)
            if (string.IsNullOrWhiteSpace(check.GetPage(n).Text)) throw new InvalidDataException(Loc.S("识别结果无法写入这个 PDF。"));
    }

    /// <summary>The invisible layer may not erase pictures, add a solid rectangle, or change page geometry.</summary>
    static bool SameAppearance(PdfDocument before, PdfDocument after, int number, CancellationToken cancel)
    {
        cancel.ThrowIfCancellationRequested();
        using var a = before.GetPage((uint)(number - 1));
        using var b = after.GetPage((uint)(number - 1));
        if (Math.Abs(a.Size.Width - b.Size.Width) >= .5 || Math.Abs(a.Size.Height - b.Size.Height) >= .5 || a.Rotation != b.Rotation) return false;
        double scale = 400 / Math.Max(1, Math.Max(a.Size.Width, a.Size.Height));
        uint width = Math.Max(1, (uint)Math.Round(a.Size.Width * scale)), height = Math.Max(1, (uint)Math.Round(a.Size.Height * scale));
        byte[] Render(PdfPage page)
        {
            using var stream = new InMemoryRandomAccessStream();
            page.RenderToStreamAsync(stream, new PdfPageRenderOptions
            {
                DestinationWidth = width, DestinationHeight = height, BackgroundColor = Windows.UI.Color.FromArgb(255, 255, 255, 255),
            }).AsTask(cancel).GetAwaiter().GetResult();
            stream.Seek(0);
            var decoder = BitmapDecoder.CreateAsync(stream).AsTask(cancel).GetAwaiter().GetResult();
            using var bitmap = decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Rgba8, BitmapAlphaMode.Premultiplied).AsTask(cancel).GetAwaiter().GetResult();
            var bytes = new byte[bitmap.PixelWidth * bitmap.PixelHeight * 4];
            bitmap.CopyToBuffer(bytes.AsBuffer());
            return bytes;
        }
        var first = Render(a);
        var second = Render(b);
        if (first.Length != second.Length || first.Length == 0) return false;
        long inkBefore = 0, inkAfter = 0, difference = 0;
        static int Ink(byte[] rgba, int i) => 255 - (77 * rgba[i] + 150 * rgba[i + 1] + 29 * rgba[i + 2]) / 256;
        for (int i = 0; i < first.Length; i += 4)
        {
            int ai = Ink(first, i), bi = Ink(second, i);
            inkBefore += ai;
            inkAfter += bi;
            difference += Math.Abs(ai - bi);
        }
        double pixels = first.Length / 4.0;
        return difference < 3 * pixels && Math.Abs(inkBefore - inkAfter) <= Math.Max(.05 * pixels, .1 * inkBefore);
    }

    /// <summary>One page as shown (crop box, rotation), its long side about 2600 pixels whatever size the page says it is, read;
    /// when little comes out, with the other languages, then turned (pages scanned sideways or upside down).</summary>
    static OcrPageResult RecognizePage(List<OcrEngine> engines, PdfDocument pdf, string path, int number, bool anew, CancellationToken cancel)
    {
        using var page = pdf.GetPage((uint)(number - 1));
        var size = page.Size;
        double longSide = Math.Max(Math.Max(size.Width, size.Height), 1);
        double scale = Math.Min(Math.Min(6, 2600 / longSide), (OcrEngine.MaxImageDimension - 1) / longSide);
        uint width = Math.Max(1, (uint)Math.Round(size.Width * scale)), height = Math.Max(1, (uint)Math.Round(size.Height * scale));
        using var stream = new InMemoryRandomAccessStream();
        page.RenderToStreamAsync(stream, new PdfPageRenderOptions { DestinationWidth = width, DestinationHeight = height, BackgroundColor = Windows.UI.Color.FromArgb(255, 255, 255, 255) })
            .AsTask(cancel).GetAwaiter().GetResult();
        var decoder = BitmapDecoder.CreateAsync(stream).AsTask(cancel).GetAwaiter().GetResult();

        (List<OcrLine> Lines, OcrQuality.Reading Text, double Angle, int Width, int Height) Read(OcrEngine engine, BitmapRotation rotation)
        {
            var transform = new BitmapTransform { Rotation = rotation };
            using var bitmap = decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, transform,
                ExifOrientationMode.IgnoreExifOrientation, ColorManagementMode.DoNotColorManage).AsTask(cancel).GetAwaiter().GetResult();
            var result = engine.RecognizeAsync(bitmap).AsTask(cancel).GetAwaiter().GetResult();
            var lines = new List<OcrLine>();
            foreach (var line in result.Lines)
            {
                // Chinese comes back a character (or a few) per word: each its own box, as Vision's.
                var words = line.Words.Where(w => w.Text.Length > 0 && w.BoundingRect.Width > 0 && w.BoundingRect.Height > 0)
                    .Select(w => new OcrWord(w.Text, w.BoundingRect.X, w.BoundingRect.Y, w.BoundingRect.Width, w.BoundingRect.Height)).ToList();
                if (words.Count > 0) lines.Add(OcrQuality.Joined(new OcrLine(words)));
            }
            return (lines, OcrQuality.Of(lines), result.TextAngle ?? 0, bitmap.PixelWidth, bitmap.PixelHeight);
        }

        // The reader for Chinese first: it reads English too. What does not come out as text is read with the others, and turned
        // (pages scanned sideways or upside down); Latin letters, with the reader of a Latin language when Windows has one.
        var best = Read(engines[0], BitmapRotation.None);
        int turn = 0;
        var engine = engines[0];
        bool Better((List<OcrLine> Lines, OcrQuality.Reading Text, double Angle, int Width, int Height) reading) => reading.Text.Score > best.Text.Score * 1.1 + 4;
        if (!best.Text.IsText || Math.Abs(best.Angle) > 45)
            foreach (var (rotation, degrees) in new[] { (BitmapRotation.Clockwise90Degrees, 90), (BitmapRotation.Clockwise270Degrees, 270), (BitmapRotation.Clockwise180Degrees, 180) })
            {
                var reading = Read(engine, rotation);
                if (Better(reading)) { best = reading; turn = degrees; }
                if (best.Text.IsText && turn == degrees) break;
            }
        var upright = turn switch { 90 => BitmapRotation.Clockwise90Degrees, 180 => BitmapRotation.Clockwise180Degrees, 270 => BitmapRotation.Clockwise270Degrees, _ => BitmapRotation.None };
        foreach (var other in engines.Skip(1))
        {
            bool latin = IsLatin(other);
            if (best.Text.IsText && !(latin && best.Text.IsLatin)) continue;
            var reading = Read(other, upright);
            // (A reader of the page's own script: it need not do better by much.)
            if (Better(reading) || (latin && best.Text.IsLatin && reading.Text.IsLatin && reading.Text.Score >= best.Text.Score)) { best = reading; engine = other; }
        }
        // Windows gives the words of a page that tilts where they would be with it straightened about its middle.
        if (Math.Abs(best.Angle) is >= 0.2 and <= 40)
        {
            double angle = best.Angle * Math.PI / 180, cx = best.Width / 2.0, cy = best.Height / 2.0;
            double dx = cx * Math.Cos(angle) + cy * Math.Sin(angle) - cx, dy = -cx * Math.Sin(angle) + cy * Math.Cos(angle) - cy;
            best = best with { Lines = best.Lines.Select(l => new OcrLine(l.Words.Select(w => w with { X = w.X + dx, Y = w.Y + dy }).ToList()) { Angle = angle }).ToList() };
        }
        // What is text on the page already (a footer, a stamp drawn as text) is not put there twice.
        var text = ScannedPdf.TextOn(path, number, best.Width, best.Height, turn, hidden: !anew);
        var kept = best.Lines.Where(line =>
        {
            var box = line.Box;
            return !text.Any(t => t.X > box.MinX && t.X < box.MaxX && t.Y > box.MinY && t.Y < box.MaxY);
        }).ToList();
        return new OcrPageResult(number, best.Width, best.Height, kept) { Turn = turn, Replaces = anew };
    }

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
