using Folio.Core;
using Windows.Data.Pdf;
using Windows.Storage.Streams;

namespace Folio.App;

/// <summary>PDFs for Windows' own renderer (Windows.Data.Pdf): recognising scans, pictures' text, and the pages folio-cli shows
/// (which has this file too).</summary>
static class WindowsPdf
{
    /// <summary>The document as Windows reads it, and the stream it reads from. (Not by way of StorageFile: it takes no path over
    /// 260 characters, and none on some network and mapped drives.)</summary>
    public static IRandomAccessStream Open(string path, out PdfDocument document, CancellationToken cancel = default)
    {
        var stream = (ScannedPdf.ToRender(path) is { } copy ? new MemoryStream(copy)
            : (Stream)new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)).AsRandomAccessStream();
        try { document = PdfDocument.LoadFromStreamAsync(stream).AsTask(cancel).GetAwaiter().GetResult(); }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            stream.Dispose();
            // Windows does not know every kind of protection (AES-256): then without it.
            if (!ScannedPdf.IsEncrypted(path)) throw;
            stream = new MemoryStream(ScannedPdf.Decrypted(path)).AsRandomAccessStream();
            document = PdfDocument.LoadFromStreamAsync(stream).AsTask(cancel).GetAwaiter().GetResult();
        }
        return stream;
    }
}
