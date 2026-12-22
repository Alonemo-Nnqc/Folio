namespace Folio.Core.Tests;

/// <summary>Text boxes and pens as the 1.4 reader writes them (the same as the Mac): a text box's colour is its text's,
/// in its default appearance with its size, on no background; a pen keeps its width.</summary>
public class ReaderAnnotationTests
{
    [Fact]
    public void ATextBoxIsItsTextInItsColourAndSize()
    {
        var copy = Path.Combine(Path.GetTempPath(), $"folio-textbox-{Guid.NewGuid():N}.pdf");
        File.WriteAllBytes(copy, TestPdfs.OnePage());
        try
        {
            AnnotationWriter.Add(copy, [new NewAnnotation(1, "FreeText", "red", Rect: [20, 100, 200, 120], Contents: "重点", FontSize: 16)]);
            var text = System.Text.Encoding.Latin1.GetString(File.ReadAllBytes(copy));
            Assert.Contains("/DA (/Helv 16 Tf 1 0.35 0.35 rg)", text);
            // No fill: no /C, no /IC on the box.
            int start = text.IndexOf("/Subtype /FreeText", StringComparison.Ordinal);
            var body = text[start..text.IndexOf(">>\n", start, StringComparison.Ordinal)];
            Assert.DoesNotContain("/IC", body);
            Assert.DoesNotContain("/C [", body);

            // Recoloured: the text's colour changes, its font and size stay.
            long number = InkEraserTests.AnnotationNumbersOf(copy)[0];
            Assert.True(AnnotationWriter.Modify(copy, 1, number, color: "blue"));
            text = System.Text.Encoding.Latin1.GetString(File.ReadAllBytes(copy));
            Assert.Contains("/Helv 16 Tf 0.4 0.7 1 rg", text);
            Assert.DoesNotContain("1 0.35 0.35 rg) /IT", text[text.LastIndexOf("/Subtype /FreeText", StringComparison.Ordinal)..]);

            // Resized to fit its text.
            Assert.True(AnnotationWriter.Modify(copy, 1, number, contents: "重点：两行\n文字", rect: [20, 84, 200, 120]));
            text = System.Text.Encoding.Latin1.GetString(File.ReadAllBytes(copy));
            Assert.Contains("/Rect [20 84 200 120]", text);

            // Written again with a mixed colour and a new size from its bar: one change.
            Assert.True(AnnotationWriter.Modify(copy, 1, number, color: "#336699", contents: "重点", rect: [20, 96, 200, 120], fontSize: 20));
            text = System.Text.Encoding.Latin1.GetString(File.ReadAllBytes(copy));
            Assert.Contains("/Helv 20 Tf 0.2 0.4 0.6 rg", text);
        }
        finally { File.Delete(copy); }
    }

    [Fact]
    public void MixedColoursAreTheirOwn()
    {
        Assert.Equal((0.2, 0.4, 0.6), AnnotationColors.Rgb("#336699"));
        Assert.Equal("#336699", AnnotationColors.Hex("#336699"));
        Assert.Equal(AnnotationColors.Rgb("yellow"), AnnotationColors.Rgb("#XYZ"));
        var copy = Path.Combine(Path.GetTempPath(), $"folio-note-{Guid.NewGuid():N}.pdf");
        File.WriteAllBytes(copy, TestPdfs.OnePage());
        try
        {
            // A note put down and closed without words stays, in its mixed colour.
            AnnotationWriter.Add(copy, [new NewAnnotation(1, "Text", "#336699", Rect: [20, 100, 36, 119.2], Contents: "")]);
            var text = System.Text.Encoding.Latin1.GetString(File.ReadAllBytes(copy));
            Assert.Contains("/Subtype /Text", text);
            Assert.Contains("/C [0.2 0.4 0.6]", text);
        }
        finally { File.Delete(copy); }
    }

    /// <summary>A reply under a highlight (a translation, or a comment on it): a standard /IRT Text annotation on the
    /// parent's rectangle; deleting the parent takes the replies with it, deleting a reply leaves the parent.</summary>
    [Fact]
    public void RepliesAreWrittenUnderTheirParentAndRemovedWithIt()
    {
        var copy = Path.Combine(Path.GetTempPath(), $"folio-reply-{Guid.NewGuid():N}.pdf");
        File.WriteAllBytes(copy, TestPdfs.OnePage());
        string Text() => System.Text.Encoding.Latin1.GetString(File.ReadAllBytes(copy));
        try
        {
            AnnotationWriter.Add(copy, [new NewAnnotation(1, "Highlight", "yellow", Quads: [[20, 100, 100, 100, 20, 112, 100, 112]], Contents: "source")]);
            long parent = InkEraserTests.AnnotationNumbersOf(copy)[0];
            long? reply = AnnotationWriter.AddReply(copy, 1, parent, "yellow", "translation", "author");
            Assert.NotNull(reply);
            var text = Text();
            Assert.Contains($"/Subtype /Text", text);
            Assert.Contains($"/IRT {parent} 0 R /RT /R", text);
            Assert.Contains("/Rect [20 100 100 112]", text[text.LastIndexOf("/Subtype /Text", StringComparison.Ordinal)..]);
            Assert.Equal([parent, reply!.Value], InkEraserTests.AnnotationNumbersOf(copy));

            // A reply's words can be edited like any annotation's.
            Assert.True(AnnotationWriter.Modify(copy, 1, reply.Value, contents: "translation edited"));
            var edited = System.Text.Encoding.BigEndianUnicode.GetBytes("translation edited");
            var contentsHex = "FEFF" + Convert.ToHexString(edited);
            Assert.Contains($"/Contents <{contentsHex}>", Text());

            // A reply that is not under an annotation on this page is not written.
            Assert.Null(AnnotationWriter.AddReply(copy, 1, 999999, "yellow", "orphan", null));

            // Deleting a reply leaves its parent; deleting the parent takes its replies too.
            Assert.True(AnnotationWriter.Remove(copy, 1, reply.Value));
            Assert.Equal([parent], InkEraserTests.AnnotationNumbersOf(copy));
            long? second = AnnotationWriter.AddReply(copy, 1, parent, "yellow", "second", null);
            Assert.NotNull(second);
            Assert.True(AnnotationWriter.Remove(copy, 1, parent));
            Assert.Empty(InkEraserTests.AnnotationNumbersOf(copy));
        }
        finally { File.Delete(copy); }
    }

    [Fact]
    public void APenKeepsItsWidth()
    {
        var copy = Path.Combine(Path.GetTempPath(), $"folio-pen-{Guid.NewGuid():N}.pdf");
        File.WriteAllBytes(copy, TestPdfs.OnePage());
        try
        {
            AnnotationWriter.Add(copy, [new NewAnnotation(1, "Ink", "black", Strokes: [[20, 100, 280, 100]], Width: 3.5)]);
            var text = System.Text.Encoding.Latin1.GetString(File.ReadAllBytes(copy));
            Assert.Contains("/BS << /W 3.5 >>", text);
            Assert.Contains("0.11 0.11 0.12 RG 3.5 w", text);
        }
        finally { File.Delete(copy); }
    }

    /// <summary>方框 (READER-31): a standard Square with its picture, so Preview and Acrobat draw it; moved, sized, recoloured
    /// and commented in place.</summary>
    [Fact]
    public void ARectangleIsDrawnSizedAndRecoloured()
    {
        var copy = Path.Combine(Path.GetTempPath(), $"folio-rectangle-{Guid.NewGuid():N}.pdf");
        File.WriteAllBytes(copy, TestPdfs.OnePage());
        string Text() => System.Text.Encoding.Latin1.GetString(File.ReadAllBytes(copy));
        try
        {
            AnnotationWriter.Add(copy, [new NewAnnotation(1, "Square", "red", Rect: [20, 100, 200, 160], Author: "作者", Width: 3.5)]);
            var text = Text();
            Assert.Contains("/Subtype /Square /Rect [20 100 200 160] /C [1 0.35 0.35]", text);
            Assert.Contains("/BS << /W 3.5 >>", text);
            Assert.Contains("1 0.35 0.35 RG 3.5 w 21.75 101.75 176.5 56.5 re S", text);
            Assert.DoesNotContain("/IC", text);
            long number = InkEraserTests.AnnotationNumbersOf(copy)[0];

            // Sized by a handle: the picture follows, the line keeps its width.
            Assert.True(AnnotationWriter.Modify(copy, 1, number, rect: [20, 80, 240, 160]));
            Assert.Contains("1 0.35 0.35 RG 3.5 w 21.75 81.75 216.5 76.5 re S", Text());
            Assert.True(AnnotationWriter.Modify(copy, 1, number, color: "blue"));
            Assert.Contains("0.4 0.7 1 RG 3.5 w 21.75 81.75 216.5 76.5 re S", Text());

            // Moved: its picture goes with /Rect.
            long before = new FileInfo(copy).Length;
            Assert.True(AnnotationWriter.Modify(copy, 1, number, dx: 10, dy: -10));
            var tail = Text()[(int)before..];
            Assert.Contains("/Rect [30 70 250 150]", tail);
            Assert.DoesNotContain(" re S", tail);
            Assert.Contains("/AP", tail);

            Assert.True(AnnotationWriter.Modify(copy, 1, number, contents: "看这张图"));
            var read = Assert.Single(PdfAnnotations.Read(copy));
            Assert.Equal("rectangle", read.Kind);
            Assert.Equal("看这张图", read.Comment);
            Assert.True(AnnotationWriter.Remove(copy, 1, number));
            Assert.Empty(PdfAnnotations.Read(copy));
        }
        finally { File.Delete(copy); }
    }
}
