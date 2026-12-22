using System.Runtime.InteropServices.WindowsRuntime;
using Folio.Core;
using Folio.Core.Translate.Pdf;
using Windows.Data.Pdf;
using Windows.Globalization;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage.Streams;
using OcrLine = Folio.Core.OcrLine;
using OcrWord = Folio.Core.OcrWord;

namespace Folio.App;

/// <summary>Makes a scanned PDF searchable, as the Mac does (PDFTextRecognizer.swift): the pages without text are rendered by Windows
/// (Windows.Data.Pdf) and read by its OCR (Windows.Media.Ocr, Chinese when its language pack is there, else the user's languages);
/// the words become an invisible text layer (Folio.Core OcrTextLayer).</summary>
static class PdfTextRecognizer
{
    /// <summary>The pages eligible for recognition did not yield any text.</summary>
    internal sealed class NothingFound(string message) : InvalidOperationException(message);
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
    public static void Recognize(string path, string temp, bool force, bool onlyText, Action<int, int> progress, out bool poorlyRead, CancellationToken cancel)
    {
        poorlyRead = false;
        var pages = ScannedPdf.PagesNeedingOcr(path, force);
        if (pages.Count == 0) throw new NothingToRecognize();
        var engines = Engines();
        using var sourceStream = WindowsPdf.Open(path, out var pdf, cancel);
        var layers = new Dictionary<int, OcrPageResult>();
        Exception? failure = null;
        int latin = 0;
        progress(0, pages.Count);
        using (var source = PdfSource.Open(path))
            for (int i = 0; i < pages.Count; i++)
            {
                cancel.ThrowIfCancellationRequested();
                // One page that cannot be read does not cost the rest of the document its text.
                try
                {
                    // Asked for again, or not to be made out: what was read before gives way.
                    bool anew = ScannedPdf.IsToBeReadAnew(source, pages[i], asked: force);
                    var page = RecognizePage(engines, pdf, source, pages[i], anew, cancel);
                    if (OcrQuality.Of(page.Lines) is { Letters: >= 200, IsLatin: true }) latin++;
                    // (A drawing filling a page of a paper with text keeps its labels to itself.)
                    if (!onlyText || ScannedPdf.IsPageOfText(page)) layers[pages[i]] = page;
                }
                catch (Exception e) when (e is not OperationCanceledException) { failure = e; }
                // The page's pictures are Windows' memory, which .NET does not see filling up: a scanned book has hundreds.
                GC.Collect();
                progress(i + 1, pages.Count);
            }
        // Without the reader for Chinese, a Chinese scan comes back empty, or as letters that mean nothing: said as what it is. (Written
        // into the file, those would pass for its text, and it would not be read again once the reader is there.)
        bool noChinese = ImageTextServices.MissingOcr("zh") != null;
        bool gibberish = noChinese && engines.All(e => OcrQuality.KnowsWords(e.RecognizerLanguage.LanguageTag)) && OcrQuality.IsGibberish(layers.Values.SelectMany(l => l.Lines));
        if (gibberish || layers.Values.Sum(l => l.Characters) == 0)
        {
            if (failure != null) throw failure;
            throw new NothingFound(noChinese
                ? Loc.S("没有在页面上识别到文字。如果这是中文扫描件，请在 Windows 设置 ▸ 时间和语言 ▸ 语言 中为中文安装“光学字符识别”。")
                : Loc.S("没有在页面上识别到文字。"));
        }
        // Mostly Latin letters, and only the readers of other scripts to read them with: said once, after it is done.
        poorlyRead = latin * 2 > layers.Count && !engines.Any(IsLatin);
        File.Copy(path, temp, true);
        OcrTextLayer.Write(temp, layers);
        cancel.ThrowIfCancellationRequested();
        using var writtenStream = WindowsPdf.Open(temp, out var updated, cancel);
        // Incremental writes only touch the recognised pages. Decrypting is a full rewrite, so check all pages then.
        var changed = layers.Where(e => e.Value.Characters > 0).Select(e => e.Key).ToArray();
        var pagesToCheck = ScannedPdf.IsEncrypted(path) ? Enumerable.Range(1, checked((int)pdf.PageCount)) : changed;
        bool Same(int n) { bool same = SameAppearance(pdf, updated, n, cancel); GC.Collect(); return same; }
        if (updated.PageCount != pdf.PageCount || !pagesToCheck.All(Same))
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
                BitmapEncoderId = BitmapEncoder.BmpEncoderId,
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
    static OcrPageResult RecognizePage(List<OcrEngine> engines, PdfDocument pdf, PdfSource source, int number, bool anew, CancellationToken cancel)
    {
        using var page = pdf.GetPage((uint)(number - 1));
        var size = page.Size;
        double longSide = Math.Max(Math.Max(size.Width, size.Height), 1);
        double scale = Math.Min(Math.Min(6, 2600 / longSide), (OcrEngine.MaxImageDimension - 1) / longSide);
        uint width = Math.Max(1, (uint)Math.Round(size.Width * scale)), height = Math.Max(1, (uint)Math.Round(size.Height * scale));
        using var stream = new InMemoryRandomAccessStream();
        page.RenderToStreamAsync(stream, new PdfPageRenderOptions { DestinationWidth = width, DestinationHeight = height, BackgroundColor = Windows.UI.Color.FromArgb(255, 255, 255, 255),
            BitmapEncoderId = BitmapEncoder.BmpEncoderId }) // (Packing it as PNG takes longer than reading it.)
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
        var text = ScannedPdf.TextOn(source, number, best.Width, best.Height, turn, hidden: !anew);
        var kept = best.Lines.Where(line =>
        {
            var box = line.Box;
            return !text.Any(t => t.X > box.MinX && t.X < box.MaxX && t.Y > box.MinY && t.Y < box.MaxY);
        }).ToList();
        return new OcrPageResult(number, best.Width, best.Height, kept) { Turn = turn, Replaces = anew };
    }
}
