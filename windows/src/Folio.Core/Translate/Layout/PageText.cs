using System.Globalization;
using Folio.Core.Translate.Pdf;

namespace Folio.Core.Translate.Layout;

// Ports of macos/.../FolioTranslate/Layout/PageText.swift and MathDetector.swift.

public static class PageText
{
    /// <summary>
    /// The characters of a page, one per glyph drawn (duplicates drawn on top of each other count once), in drawing
    /// order, with spaces where words are apart and line breaks where the drawing jumps. Where the font does not say
    /// what a glyph is, the text PdfPig reads at that place is used (PDFKit's on macOS).
    /// </summary>
    public static List<PageChar> Characters(PdfSource source, int pageNumber, ContentInterpreter interpreter)
    {
        var glyphs = interpreter.Glyphs;
        var fonts = interpreter.Fonts;
        FallbackText? fallback = null;
        if (glyphs.Any(g => g.IsVisible && !g.Reliable)) fallback = new FallbackText(source, pageNumber);
        var runSpacing = new Dictionary<int, double>();
        for (int r = 0; r < interpreter.Runs.Count; r++)
        {
            var run = interpreter.Runs[r];
            if (run.GlyphEnd - run.GlyphStart <= 3) continue;
            var gaps = new List<double>();
            Glyph? previous = null;
            for (int k = run.GlyphStart; k < run.GlyphEnd; k++)
            {
                var g = glyphs[k];
                if (!g.IsVisible || g.Text == " ") continue;
                if (previous != null && previous.Size > 0) gaps.Add((g.Origin.X - previous.End.X) / previous.Size);
                previous = g;
            }
            var small = gaps.Where(x => x > -0.2 && x < 0.5).OrderBy(x => x).ToList();
            if (small.Count >= 3 && small[small.Count / 2] > 0.04) runSpacing[r] = small[small.Count / 2];
        }
        var chars = new List<PageChar>(glyphs.Count + glyphs.Count / 4);
        var placed = new Dictionary<(int, int), List<int>>();
        static (int, int) Key(double x, double y) => ((int)Math.Floor(x / 2), (int)Math.Floor(y / 2));
        double anchorBaseline = 0, anchorSize = 0;
        PageChar? last = null;
        bool spaceSince = false;
        for (int index = 0; index < glyphs.Count; index++)
        {
            var g = glyphs[index];
            if (!g.IsVisible || g.Size <= 0.5 || g.Size >= 400) continue;
            var text = g.Text;
            // (A space is a space: what is read at its place is the letter next to it.)
            if ((!g.Reliable && text != " ") || text == null)
                if (fallback?.TextAt(g) is { } read) text = read;
            if (text != null && text.All(ch => ch is ' ' or '\t' or ' ' || char.GetUnicodeCategory(ch) == UnicodeCategory.SpaceSeparator))
            {
                spaceSince = true;
                continue;
            }
            bool horizontal = g.IsHorizontal;
            var origin = g.Origin;
            var end = g.End;
            if (g.Depth is { } depth && horizontal) origin = origin with { Y = origin.Y - ((depth - 0.04) / 2 + 0.25) * g.Size };
            var rect = horizontal ? new Rect(origin.X, origin.Y - g.Size * 0.22, Math.Max(end.X - origin.X, 0), g.Size * 1.2) : g.Box;
            if (g.Depth != null && horizontal) rect = rect.Union(g.Box);
            var label = text ?? "�";
            var probe = Key(rect.MinX, origin.Y);
            int? duplicate = null;
            for (int dx = -1; dx <= 1 && duplicate == null; dx++)
                for (int dy = -1; dy <= 1 && duplicate == null; dy++)
                {
                    if (!placed.TryGetValue((probe.Item1 + dx, probe.Item2 + dy), out var list)) continue;
                    foreach (var c in list)
                    {
                        if (chars[c].Text == label && Math.Abs(chars[c].Rect.MinX - rect.MinX) < g.Size * 0.15
                            && Math.Abs(chars[c].Baseline - origin.Y) < g.Size * 0.15 && Math.Abs(chars[c].Size - g.Size) < g.Size * 0.1)
                        {
                            duplicate = c;
                            break;
                        }
                    }
                }
            if (duplicate is { } dup)
            {
                chars[dup].Glyphs.Add(index);
                continue;
            }
            var metrics = g.Font >= 0 && g.Font < fonts.Count ? fonts[g.Font] : null;
            var font = metrics?.Info ?? FontInfo.Unknown;
            if (g.RenderMode == 2) font = font with { IsBold = true };
            var ch = new PageChar
            {
                Text = label, Rect = rect, Size = g.Size, Baseline = origin.Y, Font = font, Color = g.Color, Run = g.Run, IsRotated = !horizontal,
                Glyphs = [index],
            };
            if (g.Depth != null && horizontal) ch.Ink = g.Box;
            if (text == null || (g.Text == null && metrics?.Info.IsSymbolic == true)) ch.IsMath = true;
            if (last is { } p)
            {
                bool newLine;
                if (p.IsRotated != ch.IsRotated) newLine = true;
                else if (ch.IsRotated) newLine = Math.Sqrt(Math.Pow(rect.MidX - p.Rect.MidX, 2) + Math.Pow(rect.MidY - p.Rect.MidY, 2)) > Math.Max(p.Size, ch.Size) * 3;
                else
                {
                    double dy = Math.Abs(origin.Y - anchorBaseline);
                    double reach = ch.Size < anchorSize * 0.9 ? anchorSize * 0.95 : Math.Max(anchorSize, ch.Size) * 0.6;
                    newLine = dy > reach || rect.MinX < p.Rect.MinX - Math.Max(p.Size, ch.Size) * 1.5 || rect.MinX - p.Rect.MaxX > Math.Max(p.Size, ch.Size) * 3;
                }
                if (newLine)
                {
                    var br = p.Clone();
                    br.Text = "\n"; br.IsNewline = true; br.IsMath = false; br.Glyphs = []; br.Run = null; br.Link = null; br.LinkTarget = null;
                    chars.Add(br);
                    anchorBaseline = origin.Y;
                    anchorSize = ch.Size;
                }
                else if (!ch.IsRotated)
                {
                    double gap = rect.MinX - p.Rect.MaxX;
                    double size = Math.Min(p.Size, ch.Size);
                    double threshold = size * (0.15 + (p.Run == ch.Run ? runSpacing.GetValueOrDefault(ch.Run ?? -1) : 0));
                    if (gap > threshold || (spaceSince && gap > size * 0.05))
                    {
                        var space = p.Clone();
                        space.Text = " "; space.IsSpace = true; space.IsMath = false; space.Glyphs = []; space.Run = null; space.Link = null; space.LinkTarget = null;
                        space.Rect = new Rect(p.Rect.MaxX, p.Rect.MinY, Math.Max(gap, 0), p.Rect.H);
                        chars.Add(space);
                    }
                    if (ch.Size > anchorSize * 1.15) { anchorBaseline = origin.Y; anchorSize = ch.Size; }
                }
            }
            else
            {
                anchorBaseline = origin.Y;
                anchorSize = ch.Size;
            }
            spaceSince = false;
            (placed.TryGetValue(probe, out var bucket) ? bucket : placed[probe] = []).Add(chars.Count);
            chars.Add(ch);
            last = ch;
        }
        return JoinAccents(chars);
    }

    static readonly Dictionary<string, string> AccentMarks = new()
    {
        ["`"] = "\u0300", ["´"] = "\u0301", ["ˆ"] = "\u0302", ["˜"] = "\u0303", ["¯"] = "\u0304", ["˘"] = "\u0306",
        ["˙"] = "\u0307", ["¨"] = "\u0308", ["˚"] = "\u030A", ["˝"] = "\u030B", ["ˇ"] = "\u030C", ["¸"] = "\u0327", ["˛"] = "\u0328",
    };

    /// <summary>Accents TeX draws apart from their letters ("Galv" "˜" "a" "o"): one character each, as written ("Galvão").
    /// An accent over a variable (x̂) stays a sign of the formula.</summary>
    public static List<PageChar> JoinAccents(List<PageChar> chars)
    {
        if (!chars.Any(c => AccentMarks.ContainsKey(c.Text))) return chars;
        static bool Letter(PageChar c) => c.Text.Length > 0 && char.IsLetter(c.Text, 0);
        bool IsLetterBesides(int k, PageChar c) =>
            k >= 0 && k < chars.Count && !chars[k].IsSpace && !chars[k].IsNewline && chars[k].Font.Name == c.Font.Name && Letter(chars[k])
            && Math.Max(chars[k].Rect.MinX - c.Rect.MaxX, c.Rect.MinX - chars[k].Rect.MaxX) < c.Size * 0.15;
        var removed = new HashSet<int>();
        for (int i = 0; i < chars.Count; i++)
        {
            if (chars[i].IsSpace || chars[i].IsNewline || !AccentMarks.TryGetValue(chars[i].Text, out var mark) || removed.Contains(i)) continue;
            var accent = chars[i];
            foreach (int k in new[] { i + 1, i - 1 })
            {
                if (k < 0 || k >= chars.Count || removed.Contains(k)) continue;
                var letter = chars[k];
                if (letter.IsSpace || letter.IsNewline || letter.IsMath || letter.Text.Length != 1 || !Letter(letter) || letter.Font.Name != accent.Font.Name
                    || MathDetector.IsMathFont(letter.Font.Name) || Math.Abs(letter.Size - accent.Size) >= letter.Size * 0.1
                    || Math.Min(letter.Rect.MaxX, accent.Rect.MaxX) - Math.Max(letter.Rect.MinX, accent.Rect.MinX) <= Math.Min(letter.Rect.W, accent.Rect.W) * 0.5
                    // In a word: letters of its font on either side.
                    || (!IsLetterBesides(Math.Min(i, k) - 1, letter) && !IsLetterBesides(Math.Max(i, k) + 1, letter))) continue;
                var plain = letter.Text switch { "ı" => "i", "ȷ" => "j", var t => t };
                var joined = (plain + mark).Normalize(System.Text.NormalizationForm.FormC);
                if (joined.Length != 1) continue;
                letter.Text = joined;
                letter.Glyphs = letter.Glyphs.Concat(accent.Glyphs).Order().ToList();
                removed.Add(i);
                break;
            }
        }
        return removed.Count == 0 ? chars : chars.Where((_, i) => !removed.Contains(i)).ToList();
    }

    /// <summary>The text PdfPig reads and where it is, for glyphs whose font does not say what they are.</summary>
    sealed class FallbackText
    {
        readonly List<(string Text, Rect Rect)> _items = [];
        readonly Dictionary<int, List<int>> _buckets = [];
        const double BucketHeight = 6;

        public FallbackText(PdfSource source, int pageNumber)
        {
            try
            {
                var page = source.Document.GetPage(pageNumber);
                foreach (var letter in page.Letters)
                {
                    var text = letter.Value;
                    if (string.IsNullOrWhiteSpace(text)) continue;
                    var b = letter.BoundingBox;
                    var rect = new Rect(b.Left, b.Bottom, b.Width, b.Height);
                    if (rect.W <= 0 && rect.H <= 0) continue;
                    int k = _items.Count;
                    _items.Add((text, rect));
                    int key = (int)Math.Floor(rect.MidY / BucketHeight);
                    (_buckets.TryGetValue(key, out var list) ? list : _buckets[key] = []).Add(k);
                }
            }
            catch { }
        }

        public string? TextAt(Glyph g)
        {
            var box = g.Box;
            var found = new List<(double X, string Text)>();
            int lo = (int)Math.Floor((box.MinY - 2) / BucketHeight), hi = (int)Math.Floor((box.MaxY + 2) / BucketHeight);
            if (hi - lo >= 200) return null;
            var area = box.InsetBy(-0.3, -1);
            for (int b = lo; b <= hi; b++)
            {
                if (!_buckets.TryGetValue(b, out var list)) continue;
                foreach (var k in list)
                {
                    var item = _items[k];
                    if (area.Contains(item.Rect.Center)) found.Add((item.Rect.MinX, item.Text));
                }
            }
            if (found.Count == 0) return null;
            var text = string.Concat(found.OrderBy(f => f.X).Select(f => f.Text));
            return FontEncoding.Usable(text) ? text : null;
        }
    }

    /// <summary>The run's em box in page space (rotated runs: the bounding box of the rotated box).</summary>
    public static Rect Box(this TextRun run)
    {
        var up = new Pt(-Math.Sin(run.Angle) * run.FontSize, Math.Cos(run.Angle) * run.FontSize);
        var down = new Pt(-up.X * 0.25, -up.Y * 0.25);
        return Rect.Bounds([
            new Pt(run.Origin.X + down.X, run.Origin.Y + down.Y), new Pt(run.End.X + down.X, run.End.Y + down.Y),
            new Pt(run.Origin.X + up.X, run.Origin.Y + up.Y), new Pt(run.End.X + up.X, run.End.Y + up.Y),
        ]);
    }
}

/// <summary>
/// Marks characters that belong to formulas: glyphs from math fonts, mathematical symbols, and sub- or superscripts.
/// Inline formulas are kept as drawn (moved into the translation) instead of being translated.
/// </summary>
public static class MathDetector
{
    static readonly string[] MathFonts =
    [
        "cmmi", "cmsy", "cmex", "cmbsy", "cmmib", "msbm", "msam", "eufm", "eusm", "eurm", "rsfs", "lmmath", "math",
        "symbol", "lasy", "mathabx", "mtmi", "mtsy", "mtex", "mathematica", "euclid", "esint", "wasy", "stmary", "txsy", "pxsy", "txmi",
        "pxmi", "txex", "pxex", "rtxmi", "ntxmi", "ntxsy", "zplm", "mnsymbol", "mdput", "mdbch", "lmsy", "lmmi", "cmbrm",
        "dsrom", "bbold", "bbm", "mathdesign", "stixgeneral-italic", "xits", "fourier", "lucidanewmath",
        // Computer Modern's math fonts as Elsevier, IEEE and others name them: 51 cmmi, 59 cmr, 74 cmsy, 46 cmex.
        "advp4c4e",
    ];

    public static bool IsMathFont(string name)
    {
        var lower = name.ToLowerInvariant();
        return MathFonts.Any(lower.Contains);
    }

    public static bool IsMathScalar(int v) => v switch
    {
        >= 0x2200 and <= 0x22FF or >= 0x27C0 and <= 0x27EF or >= 0x2980 and <= 0x2AFF or >= 0x1D400 and <= 0x1D7FF or >= 0x2190 and <= 0x21FF => true,
        0x221E or 0x2032 or 0x2033 or 0x00B1 or 0x00D7 or 0x00F7 or 0x2016 => true,
        >= 0x02C6 and <= 0x02DD or >= 0x0300 and <= 0x036F or 0x00AF or 0x00A8 or 0x00B4 or 0x02D9 or >= 0x20D0 and <= 0x20FF => true,
        _ => false,
    };

    public static bool IsGreek(int v) => v is >= 0x0391 and <= 0x03C9 or >= 0x03D0 and <= 0x03F5;

    public static readonly HashSet<string> OperatorNames =
    [
        "arg", "max", "min", "argmax", "argmin", "log", "ln", "lg", "exp", "sin", "cos", "tan", "tanh", "sinh", "cosh", "arctan",
        "sigmoid", "softmax", "Softmax", "lim", "sup", "inf", "det", "tr", "diag", "sgn", "mod", "Var", "Cov", "Pr", "ker", "gcd", "erf",
    ];

    public static readonly HashSet<char> Joiners = [.. "=+-−–×·*/()[]{}|^_<>0123456789'.,:;!∗"];

    static bool IsLetter(string text) => text.Length > 0 && Rune.TryGetRuneAt(text, 0, out var r) && System.Text.Rune.IsLetter(r);

    /// <summary>Letters the symbol fonts of older journals (Elsevier, IEEE, Springer) give for "=", "+", "(" and ")": their
    /// glyphs are named after the place they sit at, not after what they draw.</summary>
    static bool IsMislabelled(string text) => text is "¼" or "þ" or "ð" or "Þ";

    sealed class Usage
    {
        public int Letters, Wrong, Single, Short, Words, Beside, Touching, Pieces;
        public bool IsSymbols;
        public readonly HashSet<string> Distinct = [];
        public int Runs => Single + Short + Words;
    }

    static bool IsVisible(PageChar c) => !c.IsSpace && !c.IsNewline;

    static bool IsLatin(PageChar c) => IsLetter(c.Text) && !IsMislabelled(c.Text) && c.Text[0] < 0x2E80;

    /// <summary>
    /// The fonts of a document that set its formulas, by what is set in them: names say little ("AdvP4C4E51", "F13").
    /// The pages are the characters of all its pages.
    /// A symbol font: signs under wrong names, no words. A font of variables: its letters stand alone,
    /// many times or right against a formula. The upright font
    /// beside those: digits, brackets and names of functions, next to the other two.
    /// </summary>
    public static HashSet<string> Faces(IReadOnlyList<List<PageChar>> pages)
    {
        // What the running text is set in is no font of formulas, whatever is in it (Icelandic has "ð" and "þ").
        var letters = new Dictionary<string, int>();
        foreach (var chars in pages)
            foreach (var c in chars)
                if (IsVisible(c) && IsLatin(c)) letters[c.Font.Name] = letters.GetValueOrDefault(c.Font.Name) + 1;
        double share = letters.Values.Sum() * 0.1;
        var textFaces = letters.Where(kv => kv.Value >= share).Select(kv => kv.Key).ToHashSet();
        var split = pages.Select(Pieces).ToList();
        var usage = new Dictionary<string, Usage>();
        // Never fonts of formulas: typewriter type (code, addresses) and fonts with Chinese characters in them.
        var excluded = new HashSet<string>();
        for (int page = 0; page < pages.Count; page++)
        {
            var chars = pages[page];
            // Letters one by one with spaces between: a spaced-out heading ("a r t i c l e").
            int spelled = 0, spelledEnd = -9;
            foreach (var (font, from, to) in split[page])
            {
                if (!usage.TryGetValue(font, out var u)) usage[font] = u = new Usage();
                u.Pieces++;
                if (chars[from].Font.IsMathSymbols) u.IsSymbols = true;
                if (FontInfo.IsTypewriter(font)) excluded.Add(font);
                if (from == to && IsLatin(chars[from]))
                {
                    spelled = from == spelledEnd + 2 && chars[spelledEnd].Font.Name == font ? spelled + 1 : 1;
                    spelledEnd = to;
                    if (spelled == 4) u.Words++;
                }
                int i = from, apart = 0, apartEnd = -9;
                while (i <= to)
                {
                    if (IsMislabelled(chars[i].Text)) u.Wrong++;
                    if (!excluded.Contains(font) && chars[i].Text.EnumerateRunes().Any(r => r.Value is >= 0x2E80 and < 0xFB00 and not (>= 0xE000 and <= 0xF8FF))) excluded.Add(font);
                    if (!IsLatin(chars[i])) { i++; continue; }
                    int j = i;
                    // Letters far apart are not a word.
                    while (j < to && IsLatin(chars[j + 1]) && chars[j + 1].Rect.MinX - chars[j].Rect.MaxX < chars[j].Size * 0.15) j++;
                    var word = string.Concat(chars.Skip(i).Take(j - i + 1).Select(c => c.Text));
                    u.Letters += j - i + 1;
                    if (word.Any(ch => ch is >= '\uFB00' and <= '\uFB06') || InWord(i, j, chars, textFaces)) u.Words++;
                    else if (j == i)
                    {
                        u.Single++;
                        u.Distinct.Add(word);
                        apart = apartEnd == i - 1 && chars[i].Rect.MinX > chars[i - 1].Rect.MaxX && chars[i].Rect.MinX - chars[i - 1].Rect.MaxX < chars[i].Size * 0.6 ? apart + 1 : 1;
                        apartEnd = i;
                        if (apart == 4) u.Words++;
                    }
                    else if (OperatorNames.Contains(word) || j - i < 3) u.Short++;
                    else u.Words++;
                    i = j + 1;
                }
            }
        }
        var others = usage.Where(kv => !textFaces.Contains(kv.Key) && !excluded.Contains(kv.Key)).ToList();
        var result = new HashSet<string>();
        foreach (var (name, u) in others)
            if (u.IsSymbols || (u.Wrong >= 2 && u.Words == 0 && u.Letters <= u.Wrong)
                || (u.Single >= 6 && u.Distinct.Count >= 2 && u.Words == 0 && u.Single >= u.Runs * 0.85)) result.Add(name);
        bool hasVariables = result.Count > 0;
        for (int page = 0; page < pages.Count; page++)
        {
            var chars = pages[page];
            bool IsFormula(int? k) => k is { } kk && (result.Contains(chars[kk].Font.Name) || IsMathFont(chars[kk].Font.Name));
            foreach (var (font, from, to) in split[page])
            {
                if (result.Contains(font)) continue;
                int? p = PreviousVisible(from, chars), n = NextVisible(to, chars);
                if (IsFormula(p) || IsFormula(n)) usage[font].Beside++;
                if (from == to && IsLatin(chars[from]) && ((p == from - 1 && IsFormula(p)) || (n == to + 1 && IsFormula(n)))) usage[font].Touching++;
            }
        }
        foreach (var (name, u) in others)
            // Letters that are never words, right against a formula ("σ(w)", the only σ of a page): once is enough.
            if (u.Touching > 0 && u.Words == 0 && u.Short == 0) result.Add(name);
            else if (hasVariables && !result.Contains(name) && u.Pieces >= 3 && u.Beside >= u.Pieces * 0.6 && u.Words <= u.Runs * 0.2) result.Add(name);
        return result;
    }

    /// <summary>Pieces of text set in one font without a break.</summary>
    static List<(string Font, int From, int To)> Pieces(List<PageChar> chars)
    {
        var result = new List<(string, int, int)>();
        int i = 0;
        while (i < chars.Count)
        {
            if (!IsVisible(chars[i]) || chars[i].Font.Name.Length == 0) { i++; continue; }
            int j = i;
            while (j + 1 < chars.Count && IsVisible(chars[j + 1]) && chars[j + 1].Font.Name == chars[i].Font.Name) j++;
            result.Add((chars[i].Font.Name, i, j));
            i = j + 1;
        }
        return result;
    }

    /// <summary>Part of a word set in more than one font (its ligatures, its small capitals), or of an abbreviation ("i.e.").</summary>
    static bool InWord(int i, int j, List<PageChar> chars, HashSet<string> textFaces)
    {
        bool Touches(int k, int o)
        {
            if (o < 0 || o >= chars.Count) return false;
            var a = chars[k];
            var b = chars[o];
            return IsLatin(b) && b.Font.Name != a.Font.Name && textFaces.Contains(b.Font.Name)
                && Math.Abs(b.Size - a.Size) < a.Size * 0.05 && Math.Abs(b.Baseline - a.Baseline) < a.Size * 0.05
                && Math.Max(b.Rect.MinX - a.Rect.MaxX, a.Rect.MinX - b.Rect.MaxX) < a.Size * 0.1;
        }
        bool Dotted(int dot, int letter) =>
            Math.Min(dot, letter) >= 0 && Math.Max(dot, letter) < chars.Count && chars[dot].Text == "." && IsLatin(chars[letter]) && chars[letter].Font.Name == chars[i].Font.Name;
        return Touches(i, i - 1) || Touches(j, j + 1) || Dotted(j + 1, j + 2) || Dotted(i - 1, i - 2);
    }

    static bool IsGreekCapital(string text) => text.Length == 1 && "ΓΔΘΛΞΠΣΦΨΩ".Contains(text[0]);

    /// <summary>"10 kΩ" and "ΔF508" are a unit and a name, not a formula.</summary>
    static bool IsUnitOrName(int i, List<PageChar> chars)
    {
        bool IsLetterOrDigit(int k) => k >= 0 && k < chars.Count && IsVisible(chars[k]) && chars[k].Text.Length > 0 && char.IsAsciiLetterOrDigit(chars[k].Text[0]);
        if (chars[i].Text == "Ω" && IsLetterOrDigit(i - 1)) return true;
        return IsLetterOrDigit(i + 1) && IsLetterOrDigit(i + 2) && !chars[i + 1].IsMath && !chars[i + 2].IsMath;
    }

    /// <summary>Numbers around a sign or after a relation belong to the formula, spaces and all: "3 × 3", "σ = 8". Sent
    /// apart, a translator writes the sign itself and the formula is left over.</summary>
    static void TakeNumbers(List<PageChar> chars)
    {
        bool Inside(int k) => k >= 0 && k < chars.Count;
        bool IsDigit(int k) => Inside(k) && chars[k].Text.Length == 1 && char.IsAsciiDigit(chars[k].Text[0]);
        // The number starting (or ending) at i: up to where, going by step; null when it is part of a word.
        int? Number(int i, int step)
        {
            int k = i;
            if (step > 0 && Inside(i) && chars[i].Text is "-" or "−" or ".") k++;
            if (!IsDigit(k)) return null;
            while (IsDigit(k + step) || (Inside(k + step) && chars[k + step].Text is "." or "," && IsDigit(k + 2 * step))) k += step;
            int beyond = k + step;
            if (!Inside(beyond)) return k;
            var next = chars[beyond];
            if (step > 0 && next.Text == "%") return beyond;
            if (IsVisible(next) && !next.IsMath && (IsLetter(next.Text) || next.Text == "-")) return null;
            return k;
        }
        // A letter by itself, whatever it is set in: beside a relation it is a variable ("X ∈ …" with a bold X).
        bool IsVariable(int k)
        {
            bool Stands(int o) => !Inside(o) || !IsVisible(chars[o]) || chars[o].IsMath || (chars[o].Text.Length == 1 && "()[]{},;:|=<>".Contains(chars[o].Text[0]));
            return chars[k].Text.Length == 1 && char.IsAsciiLetter(chars[k].Text[0]) && Stands(k - 1) && Stands(k + 1);
        }
        int? From(int k) => chars[k].IsMath || IsVariable(k) ? k : Number(k, -1);
        int? To(int k) => chars[k].IsMath || IsVariable(k) ? k : Number(k, 1);
        for (int pass = 0; pass < 3; pass++)
            for (int i = 0; i < chars.Count; i++)
            {
                bool isSign = chars[i].Text is "×" or "∗" or "±" or "·";
                if (!isSign && chars[i].Text is not ("=" or "<" or ">" or "≤" or "≥" or "≈" or "∼" or "≠" or "∈" or "∉" or "⊂" or "⊆" or "→")) continue;
                if (PreviousVisible(i, chars) is not { } p || NextVisible(i, chars) is not { } n || i - p > 2 || n - i > 2) continue;
                if ((isSign ? From(p) : chars[p].IsMath || IsVariable(p) ? p : null) is not { } from || To(n) is not { } to) continue;
                for (int k = from; k <= to; k++) chars[k].IsMath = true;
            }
    }

    /// <summary>Sets IsMath on chars (one page, reading order). The faces are the document's fonts of formulas (<see cref="Faces"/>).</summary>
    public static void Mark(List<PageChar> chars, HashSet<string>? faces = null)
    {
        faces ??= Faces([chars]);
        var fontCounts = new Dictionary<string, int>();
        int visible = 0;
        foreach (var c in chars)
        {
            if (c.IsSpace || c.IsNewline || !IsLetter(c.Text)) continue;
            fontCounts[c.Font.Name] = fontCounts.GetValueOrDefault(c.Font.Name) + 1;
            visible++;
        }
        var textFaces = fontCounts.Where(kv => kv.Value >= 200 && kv.Value >= visible * 0.4).Select(kv => kv.Key).ToHashSet();
        // Upright Greek capitals are variables ("the parameters Θ"), except where the text itself is Greek.
        bool greekText = chars.Count(c => c.Text.EnumerateRunes().Any(r => IsGreek(r.Value))) * 5 > visible;
        // 1. Characters that are math by themselves.
        for (int i = 0; i < chars.Count; i++)
        {
            var c = chars[i];
            if (c.IsSpace || c.IsNewline) continue;
            var runes = c.Text.EnumerateRunes().Select(r => r.Value).ToList();
            if (IsMathFont(c.Font.Name) && !c.Font.Name.ToLowerInvariant().Contains("cmr") && !textFaces.Contains(c.Font.Name)) c.IsMath = true;
            else if (faces.Contains(c.Font.Name)) c.IsMath = true;
            else if (c.Ink != null) c.IsMath = true;
            else if (runes.Any(IsMathScalar)) c.IsMath = true;
            else if (runes.Any(IsGreek) && (c.Font.IsItalic || IsMathFont(c.Font.Name))) c.IsMath = true;
            else if (!greekText && IsGreekCapital(c.Text) && !IsUnitOrName(i, chars)) c.IsMath = true;
        }
        // 1b. A letter standing alone in italic type is a variable.
        for (int i = 0; i < chars.Count; i++)
        {
            var c = chars[i];
            if (c.IsMath || !c.Font.IsItalic || Text.Graphemes(c.Text) != 1 || !IsLetter(c.Text) || c.IsSpace || c.IsNewline) continue;
            var before = i > 0 ? chars[i - 1] : null;
            var after = i + 1 < chars.Count ? chars[i + 1] : null;
            static bool Separate(PageChar? o) => o == null || o.IsSpace || o.IsNewline || o.IsMath || (o.Text.Length == 1 && "()[]{},.;:=+−-<>|/".Contains(o.Text[0]));
            if (!Separate(before) || !Separate(after)) continue;
            if (after?.Text == "." && i + 2 < chars.Count && IsLetter(chars[i + 2].Text)) continue;
            if (before?.Text == "." && i >= 2 && IsLetter(chars[i - 2].Text)) continue;
            if (c.Text is not ("a" or "A" or "I")) c.IsMath = true;
            else
            {
                var p = PreviousVisible(i, chars);
                var n = NextVisible(i, chars);
                const string operators = "=+−-<>×·";
                bool Near(int? k) => k is { } kk && (chars[kk].IsMath || (chars[kk].Text.Length == 1 && operators.Contains(chars[kk].Text[0])));
                if (Near(p) || Near(n)) c.IsMath = true;
            }
        }
        // 1c. Operator names set in roman are maths when maths or an argument list is next to them.
        int w = 0;
        while (w < chars.Count)
        {
            if (chars[w].IsSpace || chars[w].IsNewline || !IsLetter(chars[w].Text)) { w++; continue; }
            int e = w;
            while (e + 1 < chars.Count && !chars[e + 1].IsSpace && !chars[e + 1].IsNewline && IsLetter(chars[e + 1].Text) && !chars[e + 1].IsMath) e++;
            var word = string.Concat(chars.Skip(w).Take(e - w + 1).Select(c => c.Text));
            if (OperatorNames.Contains(word) && chars.Skip(w).Take(e - w + 1).All(c => !c.IsMath))
            {
                var p = PreviousVisible(w, chars);
                var n = NextVisible(e, chars);
                bool nextIsArgument = n is { } nk && chars[nk].Text is "(" or "[";
                if ((p is { } pk && chars[pk].IsMath) || (n is { } nk2 && chars[nk2].IsMath) || nextIsArgument)
                    for (int k = w; k <= e; k++) chars[k].IsMath = true;
            }
            w = e + 1;
        }
        // 2. Sub- and superscripts: smaller and off the baseline of the text around them.
        for (int i = 0; i < chars.Count; i++)
        {
            var c = chars[i];
            if (c.IsSpace || c.IsNewline || c.IsMath || c.Run == null) continue;
            if (Neighbour(i, chars) is not { } host) continue;
            if (c.Size < host.Size * 0.82 && Math.Abs(c.Baseline - host.Baseline) > host.Size * 0.12) c.IsMath = true;
        }
        // 3. Grow formulas over touching operators and digits, and over spaces between two formula parts.
        bool changed = true;
        int passes = 0;
        while (changed && passes < 4)
        {
            changed = false;
            passes++;
            for (int i = 0; i < chars.Count; i++)
            {
                var c = chars[i];
                if (c.IsMath || c.IsNewline) continue;
                var prev = PreviousVisible(i, chars);
                var next = NextVisible(i, chars);
                if (c.IsSpace)
                {
                    if (prev is { } p && next is { } n && chars[p].IsMath && chars[n].IsMath && chars[n].Rect.MinX - chars[p].Rect.MaxX < chars[p].Size * 0.9)
                    {
                        c.IsMath = true;
                        changed = true;
                    }
                    continue;
                }
                if (c.Text.Length != 1 || !Joiners.Contains(c.Text[0])) continue;
                bool touchesPrev = prev is { } pp && pp == i - 1 && chars[pp].IsMath;
                bool touchesNext = next is { } nn && nn == i + 1 && chars[nn].IsMath;
                if (".,:;!".Contains(c.Text[0]) && !touchesNext) continue;
                if (touchesPrev || touchesNext)
                {
                    c.IsMath = true;
                    changed = true;
                }
            }
        }
        TakeNumbers(chars);
        // 4. Drop single math-marked spaces at the edges of formulas.
        for (int i = 0; i < chars.Count; i++)
        {
            if (!chars[i].IsMath || !chars[i].IsSpace) continue;
            var p = PreviousVisible(i, chars);
            var n = NextVisible(i, chars);
            if (!(p is { } pk && chars[pk].IsMath) || !(n is { } nk && chars[nk].IsMath)) chars[i].IsMath = false;
        }
    }

    static int? PreviousVisible(int i, List<PageChar> chars)
    {
        for (int j = i - 1; j >= 0; j--)
        {
            if (chars[j].IsNewline) return null;
            if (!chars[j].IsSpace) return j;
        }
        return null;
    }

    static int? NextVisible(int i, List<PageChar> chars)
    {
        for (int j = i + 1; j < chars.Count; j++)
        {
            if (chars[j].IsNewline) return null;
            if (!chars[j].IsSpace) return j;
        }
        return null;
    }

    static PageChar? Neighbour(int i, List<PageChar> chars)
    {
        var c = chars[i];
        foreach (var step in new[] { -1, 1 })
        {
            int j = i + step, seen = 0;
            while (j >= 0 && j < chars.Count && seen < 6)
            {
                var o = chars[j];
                if (o.IsNewline) break;
                j += step;
                if (o.IsSpace || o.IsRotated || o.Run == null) continue;
                seen++;
                if (Math.Abs(o.Baseline - c.Baseline) > o.Size * 0.7 || Math.Abs(o.Rect.MinX - c.Rect.MinX) > o.Size * 8) continue;
                if (o.Size >= c.Size * 1.15 && o.Size <= c.Size * 2.2) return o;
            }
        }
        return null;
    }
}

file static class Rune
{
    public static bool TryGetRuneAt(string s, int index, out System.Text.Rune rune) => System.Text.Rune.TryGetRuneAt(s, index, out rune);
}
