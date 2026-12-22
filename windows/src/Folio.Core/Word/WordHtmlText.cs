using System.Net;
using System.Text;
using System.Text.RegularExpressions;

namespace Folio.Core.Word;

/// <summary>
/// Turns the HTML citeproc-js emits for citations and bibliography entries into plain text and styled runs for Word.
/// citeproc's markup is limited to inline emphasis, superscript/subscript, small caps and bibliography block divs.
/// </summary>
public static class WordHtmlText
{
    static readonly Regex WhitespaceBetweenTags = new(@">\s*[\r\n]+\s*<", RegexOptions.Compiled);
    static readonly Regex Token = new(@"<[^>]*>|[^<]+", RegexOptions.Compiled | RegexOptions.Singleline);

    static readonly HashSet<string> BlockTags = new(StringComparer.OrdinalIgnoreCase)
    {
        "div", "p", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "table", "ul", "ol",
    };

    static readonly HashSet<string> VoidTags = new(StringComparer.OrdinalIgnoreCase)
    {
        "br", "hr", "img", "input", "meta", "link", "wbr",
    };

    public static WordFormattedText ParseInline(string? html) => Parse(html);

    /// <summary>A bibliography entry may wrap its label and body in csl-left-margin / csl-right-inline divs; the parser
    /// separates adjacent blocks with one space, so "[1]" and the reference do not run together.</summary>
    public static WordFormattedText ParseBibliographyEntry(string? html) => Parse(html);

    static WordFormattedText Parse(string? html)
    {
        if (string.IsNullOrWhiteSpace(html)) return new WordFormattedText();
        var normalized = WhitespaceBetweenTags.Replace(html, "><").Trim();
        var runs = new List<WordTextRun>();
        var stack = new List<Frame>();
        int italic = 0, bold = 0, superscript = 0, subscript = 0, smallCaps = 0;
        bool hasContent = false, needsSeparator = false;

        void AddRun(string text, bool neutral = false)
        {
            if (text.Length == 0) return;
            if (!neutral && runs.Count > 0 && SameStyle(runs[^1], italic > 0, bold > 0, superscript > 0, subscript > 0, smallCaps > 0))
            {
                runs[^1].Text += text;
                return;
            }
            runs.Add(new WordTextRun
            {
                Text = text,
                Italic = neutral ? false : italic > 0,
                Bold = neutral ? false : bold > 0,
                Superscript = neutral ? false : superscript > 0,
                Subscript = neutral ? false : subscript > 0,
                SmallCaps = neutral ? false : smallCaps > 0,
            });
        }

        void AddContentText(string text)
        {
            if (needsSeparator && hasContent && !EndsWithWhitespace(runs)) AddRun(" ", neutral: true);
            needsSeparator = false;
            AddRun(text);
            hasContent = true;
        }

        foreach (Match match in Token.Matches(normalized))
        {
            var part = match.Value;
            if (part[0] != '<')
            {
                var text = WebUtility.HtmlDecode(part).Replace('\u00A0', ' ');
                if (text.Length == 0) continue;
                if (string.IsNullOrWhiteSpace(text))
                {
                    if (hasContent && !EndsWithWhitespace(runs) && !needsSeparator) AddRun(" ");
                    continue;
                }
                AddContentText(text);
                continue;
            }

            // Comments and processing instructions carry no text.
            if (part.StartsWith("<!", StringComparison.Ordinal) || part.StartsWith("<?", StringComparison.Ordinal)) continue;
            var tag = ParseTag(part);
            if (tag.Name.Length == 0) continue;

            if (tag.Closing)
            {
                if (BlockTags.Contains(tag.Name) && hasContent) needsSeparator = true;
                PopFrame(stack, tag.Name, ref italic, ref bold, ref superscript, ref subscript, ref smallCaps);
                continue;
            }

            if (tag.Name.Equals("br", StringComparison.OrdinalIgnoreCase))
            {
                if (hasContent) needsSeparator = true;
                continue;
            }

            if (BlockTags.Contains(tag.Name) && hasContent) needsSeparator = true;
            if (VoidTags.Contains(tag.Name)) continue;

            var addsItalic = tag.Name is "i" or "em";
            var addsBold = tag.Name is "b" or "strong";
            var addsSup = tag.Name == "sup";
            var addsSub = tag.Name == "sub";
            var addsSmallCaps = false;
            if (tag.Name == "span") ReadInlineStyle(tag.Attributes, ref addsItalic, ref addsBold, ref addsSup, ref addsSub, ref addsSmallCaps);

            if (addsItalic) italic++;
            if (addsBold) bold++;
            if (addsSup) superscript++;
            if (addsSub) subscript++;
            if (addsSmallCaps) smallCaps++;
            stack.Add(new Frame(tag.Name, addsItalic, addsBold, addsSup, addsSub, addsSmallCaps));
        }

        TrimRuns(runs);
        return new WordFormattedText
        {
            PlainText = string.Concat(runs.Select(r => r.Text)),
            Runs = runs,
        };
    }

    static void PopFrame(List<Frame> stack, string name, ref int italic, ref int bold, ref int superscript, ref int subscript, ref int smallCaps)
    {
        for (int i = stack.Count - 1; i >= 0; i--)
        {
            if (!stack[i].Name.Equals(name, StringComparison.OrdinalIgnoreCase)) continue;
            for (int j = stack.Count - 1; j >= i; j--)
            {
                var frame = stack[j];
                if (frame.Italic) italic--;
                if (frame.Bold) bold--;
                if (frame.Superscript) superscript--;
                if (frame.Subscript) subscript--;
                if (frame.SmallCaps) smallCaps--;
            }
            stack.RemoveRange(i, stack.Count - i);
            return;
        }
    }

    static void ReadInlineStyle(string attributes, ref bool italic, ref bool bold, ref bool superscript, ref bool subscript, ref bool smallCaps)
    {
        var styleMatch = Regex.Match(attributes, @"style\s*=\s*(?:""(?<value>[^""]*)""|'(?<value>[^']*)')", RegexOptions.IgnoreCase);
        if (!styleMatch.Success) return;
        var style = styleMatch.Groups["value"].Value.Replace(" ", "").ToLowerInvariant();
        if (style.Contains("font-variant:small-caps")) smallCaps = true;
        if (style.Contains("font-style:italic")) italic = true;
        if (style.Contains("font-weight:bold") || style.Contains("font-weight:700")) bold = true;
        if (style.Contains("vertical-align:super")) superscript = true;
        if (style.Contains("vertical-align:sub")) subscript = true;
    }

    static bool SameStyle(WordTextRun run, bool italic, bool bold, bool superscript, bool subscript, bool smallCaps) =>
        run.Italic == italic && run.Bold == bold && run.Superscript == superscript && run.Subscript == subscript && run.SmallCaps == smallCaps;

    static bool EndsWithWhitespace(List<WordTextRun> runs) => runs.Count > 0 && runs[^1].Text.Length > 0 && char.IsWhiteSpace(runs[^1].Text[^1]);

    static void TrimRuns(List<WordTextRun> runs)
    {
        while (runs.Count > 0)
        {
            var trimmed = runs[0].Text.TrimStart();
            if (trimmed.Length == 0) { runs.RemoveAt(0); continue; }
            runs[0].Text = trimmed;
            break;
        }
        while (runs.Count > 0)
        {
            var trimmed = runs[^1].Text.TrimEnd();
            if (trimmed.Length == 0) { runs.RemoveAt(runs.Count - 1); continue; }
            runs[^1].Text = trimmed;
            break;
        }
        for (int i = 0; i < runs.Count; i++) if (runs[i].Text.Length == 0) { runs.RemoveAt(i); i--; }
    }

    static (string Name, bool Closing, string Attributes) ParseTag(string token)
    {
        var inner = token.Length >= 2 ? token[1..^1].Trim() : "";
        var closing = inner.StartsWith('/');
        if (closing) inner = inner[1..].Trim();
        if (inner.EndsWith('/')) inner = inner[..^1].Trim();
        int space = inner.IndexOfAny([' ', '\t', '\r', '\n']);
        var name = (space < 0 ? inner : inner[..space]).ToLowerInvariant();
        var attributes = space < 0 ? "" : inner[space..];
        return (name, closing, attributes);
    }

    sealed record Frame(string Name, bool Italic, bool Bold, bool Superscript, bool Subscript, bool SmallCaps);
}
