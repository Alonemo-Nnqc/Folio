using Folio.Core;
using Xunit;

namespace Folio.Core.Tests;

/// <summary>Annotations ▸ Export Highlights…: the same Markdown as the Mac's (ReaderWindowController.highlightsMarkdown).</summary>
[Collection("language")]
public class HighlightExportTests
{
    [Fact]
    public void QuotesEachHighlightWithItsPage()
    {
        var before = Loc.Override;
        try
        {
            Loc.Override = "zh-Hans";
            var markdown = HighlightExport.Markdown([new(1, "Deep  residual\nlearning"), new(3, "   "), new(12, "跨两行的 高亮")]);
            Assert.Equal("> Deep residual learning\n> —— 第 1 页\n\n> 跨两行的 高亮\n> —— 第 12 页\n", markdown);
            Assert.Null(HighlightExport.Markdown([new(2, " \n ")]));
            Assert.Null(HighlightExport.Markdown([]));
            Assert.Equal("Zhou_2018 - UNet - 高亮.md", HighlightExport.FileName(@"C:\Papers\Zhou_2018: UNet?.pdf".Replace('\\', Path.DirectorySeparatorChar)));
            Loc.Override = "en";
            Assert.Equal("> A % sign, %@ and %lld stay as they are\n> — page 7\n", HighlightExport.Markdown([new(7, "A % sign, %@ and %lld stay as they are")]));
            Assert.Equal("paper - Highlight.md", HighlightExport.FileName("paper.pdf"));
        }
        finally { Loc.Override = before; }
    }
}
