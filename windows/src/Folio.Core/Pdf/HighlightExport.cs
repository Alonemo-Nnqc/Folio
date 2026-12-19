namespace Folio.Core;

/// <summary>A paper's highlights as Markdown (Annotations ▸ Export Highlights…, as on the Mac): each one quoted, with
/// the page it is on, in the order the reader lists them.</summary>
public static class HighlightExport
{
    public sealed record Highlight(int Page, string Text);

    /// <summary>Null when there is nothing to export: no highlight has any text.</summary>
    public static string? Markdown(IEnumerable<Highlight> highlights)
    {
        var quotes = highlights
            .Select(h => (h.Page, Text: Text.CollapseWhitespace(h.Text ?? "")))
            .Where(h => h.Text.Length > 0)
            .Select(h => Loc.S("%@\n> —— 第 %lld 页", "> " + h.Text, h.Page))
            .ToList();
        return quotes.Count == 0 ? null : string.Join("\n\n", quotes) + "\n";
    }

    /// <summary>The file name offered for a paper's highlights: "<paper> - 高亮.md".</summary>
    public static string FileName(string paperPath) =>
        FileNamer.Sanitize($"{Path.GetFileNameWithoutExtension(paperPath)} - {Loc.S("高亮")}") + ".md";
}
