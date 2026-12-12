// folio-cli: `folio-cli mcp` for MCP clients, other commands for shells.
using Folio.Core.Agent;
using Windows.Data.Pdf;
using Windows.Storage;
using Windows.Storage.Streams;

PageImage.Render = RenderPage;
return await AgentCli.Main(args);

// Pages are drawn by Windows' own PDF component, as in the app (OCR-01).
static async Task<(byte[], int)> RenderPage(string path, int number, double left, double top, double right, double bottom)
{
    var pdf = await PdfDocument.LoadFromFileAsync(await StorageFile.GetFileFromPathAsync(path));
    if (number < 1 || number > pdf.PageCount) throw new ToolError($"{Path.GetFileName(path)} has pages 1 to {pdf.PageCount}.");
    using var page = pdf.GetPage((uint)(number - 1));
    double width = page.Size.Width * (right - left), height = page.Size.Height * (bottom - top);
    double scale = PageImage.LongSide / Math.Max(Math.Max(width, height), 1);
    using var stream = new InMemoryRandomAccessStream();
    await page.RenderToStreamAsync(stream, new PdfPageRenderOptions
    {
        SourceRect = new Windows.Foundation.Rect(page.Size.Width * left, page.Size.Height * top, width, height),
        DestinationWidth = (uint)Math.Max(1, Math.Round(width * scale)), DestinationHeight = (uint)Math.Max(1, Math.Round(height * scale)),
        BackgroundColor = Windows.UI.Color.FromArgb(255, 255, 255, 255),
    });
    var bytes = new byte[stream.Size];
    using var reader = new DataReader(stream.GetInputStreamAt(0));
    await reader.LoadAsync((uint)stream.Size);
    reader.ReadBytes(bytes);
    return (bytes, (int)pdf.PageCount);
}
