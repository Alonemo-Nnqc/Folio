using Folio.Core.Translate;
using Folio.Core.Translate.Engine;
using Folio.Core.Translate.Layout;
using Folio.Core.Translate.Pdf;

namespace Folio.Core.Tests;

/// <summary>Formulas are found whatever their fonts are called, and whole (as the macOS FormulaTests).</summary>
public class FormulaTests
{
    // Pages. T: the text. S: a journal's symbol font, its glyphs named after their places. V: its variables.

    /// <summary>Pieces of a line in their fonts, each character half an em wide.</summary>
    static string Line(double x, double y, params (char Face, string Text)[] pieces)
    {
        var o = new System.Text.StringBuilder();
        foreach (var (face, text) in pieces)
        {
            o.Append(FormattableString.Invariant($"BT /{face} 10 Tf {x} {y} Td ({text.Replace("(", "\\(").Replace(")", "\\)")}) Tj ET\n"));
            x += text.Length * 5;
        }
        return o.ToString();
    }

    static PageLayout Layout(string content)
    {
        var widths = $"/FirstChar 32 /LastChar 126 /Widths [{string.Join(' ', Enumerable.Repeat("500", 95))}]";
        const string places = "[33 /exclam 35 /uniFF11 40 /eth /Thorn 43 /thorn 45 /C0 50 /two 61 /onequarter 91 /onehalf 93 /C138 109 /C18 123 /f 125 /g]";
        string[] objects =
        [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /T 5 0 R /S 6 0 R /V 7 0 R >> >> >>",
            $"<< /Length {content.Length} >>\nstream\n{content}\nendstream",
            $"<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman /Encoding /WinAnsiEncoding {widths} >>",
            $"<< /Type /Font /Subtype /Type1 /BaseFont /AdvUnknown1 /Encoding << /Type /Encoding /Differences {places} >> {widths} >>",
            $"<< /Type /Font /Subtype /Type1 /BaseFont /AdvUnknown2 /Encoding /WinAnsiEncoding {widths} >>",
        ];
        var o = new System.Text.StringBuilder("%PDF-1.4\n");
        var offsets = new List<int>();
        for (int i = 0; i < objects.Length; i++)
        {
            offsets.Add(o.Length);
            o.Append($"{i + 1} 0 obj\n{objects[i]}\nendobj\n");
        }
        int xref = o.Length;
        o.Append($"xref\n0 {objects.Length + 1}\n0000000000 65535 f \n");
        foreach (var offset in offsets) o.Append($"{offset:D10} 00000 n \n");
        o.Append($"trailer\n<< /Size {objects.Length + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n");
        using var source = PdfSource.Open(System.Text.Encoding.ASCII.GetBytes(o.ToString()));
        return new LayoutAnalyzer().Analyze(source, [1])[0];
    }

    /// <summary>Text around the formulas, so that the page has a text face.</summary>
    static string Body(double top) =>
        string.Concat(Enumerable.Range(0, 8).Select(k => Line(50, top - k * 12, ('T', $"The running text of the paper goes on for a number of lines here, as text does {k}."))));

    [Fact]
    public void FormulasInFontsWithUnknownNamesAreKept()
    {
        var layout = Layout(
            Line(50, 700, ('T', "Let "), ('V', "G"), ('S', " = ("), ('V', "V, E"), ('S', ")"), ('T', " be the graph of all voxels and "), ('V', "x"), ('S', " 2 {"),
                 ('V', "a, b"), ('S', "}"), ('T', " one of them,"))
            + Line(50, 688, ('T', "where "), ('V', "G"), ('S', "!{"), ('T', "C, B, M"), ('S', "}"), ('T', " maps the graph and "), ('S', "["), ('V', "u, v, w"), ('S', "]"), ('T', " lists its edges."))
            + Body(640));
        Assert.Equal("Let {v1} be the graph of all voxels and {v2} one of them, where {v3} maps the graph and {v4} lists its edges.", SegmentBuilder.Segments(layout)[0].Source);
        var text = layout.Blocks[0].Text;
        Assert.Contains("G = (V, E)", text);
        Assert.Contains("x ∈ {a, b}", text);
        Assert.Contains("G→{C, B, M}", text);
    }

    [Fact]
    public void AnEquationIsKeptWhenItsNumberStandsUnderIt()
    {
        var sources = SegmentBuilder.Segments(Layout(Body(740)
            + Line(80, 620, ('V', "L"), ('S', "("), ('V', "x, y"), ('S', ") = "), ('T', "max"), ('S', "("), ('V', "x"), ('S', " + "), ('V', "y, x"), ('S', ")"), ('T', " for all inner "), ('V', "x"), ('S', " 2 {"),
                   ('V', "a, b, c"), ('S', "}"))
            + Line(320, 607, ('T', "(9)")) + Body(570))).Select(s => s.Source).ToList();
        Assert.NotEmpty(sources);
        Assert.DoesNotContain(sources, s => s.Contains("inner"));
    }

    [Fact]
    public void ATableOfSymbolsStaysATable()
    {
        var page = Body(740);
        foreach (var y in new[] { 620, 604, 540 }) page += $"50 {y} 330 0.5 re f\n";
        string[] names = ["Loss", "Dice", "Ours", "Other"];
        for (int row = 0; row < names.Length; row++)
        {
            double y = 608 - row * 17;
            page += Line(54, y, ('T', names[row]));
            for (int column = 0; column < 6; column++) page += Line(120 + column * 42, y, ('V', "uvwxyz"[(row + column) % 6].ToString()), ('S', "="), ('V', "abcdef"[column].ToString()));
        }
        var cells = Layout(page + Body(500)).Blocks.Where(b => b.Kind == BlockKind.TableCell).Select(b => b.Text).ToList();
        Assert.Contains("Loss", cells);
        Assert.Contains("Other", cells);
    }

    [Fact]
    public void LinesNumberedInFullWidthDigitsAreRead()
    {
        var lines = string.Concat(Enumerable.Range(0, 4).Select(k => Line(50, 700 - k * 12, ('S', "#"), ('T', " for each item of the list do"))));
        Assert.Contains(Layout(lines + Body(600)).Blocks, b => b.Text.Contains("１ for each item"));
    }

    // Characters.

    /// <summary>Characters half an em wide in fonts by name.</summary>
    static List<PageChar> Chars(params (string Font, string Text)[] pieces)
    {
        var result = new List<PageChar>();
        foreach (var (name, text) in pieces)
            foreach (var ch in text)
                result.Add(new PageChar { Text = ch.ToString(), Rect = new Rect(result.Count * 5, 0, 5, 12), IsSpace = ch == ' ', Size = 10, Baseline = 2, Font = FontInfo.Unknown with { Name = name }, Run = 0 });
        return result;
    }

    /// <summary>The text with what is marked as a formula in ⟦⟧.</summary>
    static string Marked(params (string Font, string Text)[] pieces)
    {
        var line = Chars(pieces);
        MathDetector.Mark(line);
        var o = "";
        bool inside = false;
        foreach (var c in line)
        {
            if (c.IsMath != inside) { o += inside ? "⟧" : "⟦"; inside = c.IsMath; }
            o += c.Text;
        }
        return o + (inside ? "⟧" : "");
    }

    [Fact]
    public void NumbersBelongToTheirFormula()
    {
        Assert.Equal("with a ⟦3 × 3⟧ kernel", Marked(("Times", "with a 3 × 3 kernel")));
        Assert.Equal("crops of ⟦700 × 605⟧ pixels", Marked(("Times", "crops of 700 × 605 pixels")));
        Assert.Equal("and ⟦σ = 0.25⟧ for all", Marked(("Times", "and "), ("CMMI10", "σ"), ("Times", " = 0.25 for all")));
        Assert.Equal("a seed = 42 is set", Marked(("Times", "a seed = 42 is set")));
        Assert.Equal("about ⟦k⟧ = 5-fold runs", Marked(("Times", "about "), ("CMMI10", "k"), ("Times", " = 5-fold runs")));
    }

    [Theory]
    [InlineData("the parameters Θ of it", "the parameters ⟦Θ⟧ of it")]
    [InlineData("a load of 10 kΩ or so", "a load of 10 kΩ or so")]
    [InlineData("the ΔF508 mutation", "the ΔF508 mutation")]
    [InlineData("ΤΟ ΣΥΣΤΗΜΑ ΤΩΝ ΘΕΩΝ", "ΤΟ ΣΥΣΤΗΜΑ ΤΩΝ ΘΕΩΝ")]
    public void UprightGreekCapitalsAreVariables(string text, string marked) => Assert.Equal(marked, Marked(("Times", text)));

    [Fact]
    public void FontsOfFormulasAreToldByWhatIsSetInThem()
    {
        var text = string.Concat(Enumerable.Repeat("the running text of the paper goes on ", 12));
        var page = Chars(("F1", text), ("F13", "x"), ("F7", "(1)"), ("F1", " and "), ("F13", "y"), ("F7", "(2)"), ("F1", " and "), ("F13", "z"), ("F7", "max"), ("F1", " and "),
                         ("F13", "u"), ("F1", " and "), ("F13", "v"), ("F1", " and "), ("F13", "w"), ("F1", " and "),
                         // A heading spaced out, code, and a bold word are text.
                         ("F20", "a r t i c l e"), ("F1", " and "), ("CMTT10", "a = b + c * d / e - f"), ("F1", " and "), ("F21", "bold words here"));
        Assert.Equal(["F13", "F7"], MathDetector.Faces([page]).Order());
        // Once is enough right against a formula; a letter by itself in the text is not one.
        Assert.Equal(["F9"], MathDetector.Faces([Chars(("F1", text), ("F9", "s"), ("CMSY10", "("), ("F1", " and "), ("F8", "b"), ("F1", " and so on"))]));
        // Icelandic is no symbol font.
        Assert.Empty(MathDetector.Faces([Chars(("F1", "það er góð þýðing og það er satt"))]));
    }

    [Fact]
    public void SymbolFontsNamedAfterTheirPlacesAreReadByPlace()
    {
        static bool Renamed(params string[] names) => FontEncoding.IsRenamedSymbolFont(names.Select((n, i) => (n, i)).ToDictionary(p => p.i, p => p.n));
        Assert.True(Renamed("onequarter", "eth", "Thorn", "C18"));
        Assert.True(Renamed("C0", "two"));
        // A text font that has them all, a font of big signs, TeX's own symbol font.
        Assert.False(Renamed("onequarter", "eth", "a", "e"));
        Assert.False(Renamed("C80", "C90"));
        Assert.False(Renamed("minus", "element", "braceleft"));
        string[] names = ["onequarter", "eth", "Thorn", "thorn", "onehalf", "C138", "C0", "C18", "two", "f", "g", "j", "eight", "seven", "exclam", "P"];
        Assert.Equal("=()+[]−⊆∈{}|∀↦→P", string.Concat(names.Select(n => FontEncoding.RenamedSymbol(n) ?? "?")));
        Assert.Null(FontEncoding.RenamedSymbol("C200"));
        Assert.True(MathDetector.IsMathFont("AdvP4C4E59"));
        Assert.False(MathDetector.IsMathFont("AdvTT5235d5a9"));
    }

    [Fact]
    public void AccentsDrawnApartJoinTheirLetters()
    {
        // The accent is drawn over the letter after it.
        static List<PageChar> Word(string font, string text)
        {
            var line = Chars((font, text));
            double shift = 0;
            for (int i = 0; i < line.Count; i++)
            {
                line[i].Rect = new Rect(line[i].Rect.MinX - shift, 0, 5, 12);
                if (line[i].Text is "˜" or "´" or "¨") shift += 5;
                line[i].Glyphs = [i];
            }
            return PageText.JoinAccents(line);
        }
        static string Text(List<PageChar> line) => string.Concat(line.Select(c => c.Text));
        var name = Word("SFRM1000", "Galv˜ao");
        Assert.Equal("Galvão", Text(name));
        Assert.Equal([4, 5], name[4].Glyphs); // both glyphs are taken out together
        Assert.Equal("naïve", Text(Word("SFRM1000", "na¨ıve")));
        // Over a variable.
        Assert.Equal("a˜xb", Text(Word("CMMI10", "a˜xb")));
    }
}
