using System.Text;
using System.Text.RegularExpressions;

namespace Folio.Core;

/// <summary>A line of Markdown as it reads, without its symbols: for the names of documents. By the rules of the editor
/// (inline.ts) and of the Mac (MarkdownInline.swift); all run shared/markdown/inline-cases.json.</summary>
public static class MarkdownInline
{
    const string Closing = "，。、；：！？）》」』】〉…,.;:!?)\\]}”’", Opening = "（《「『【〈(\\[{“‘";

    static Regex Emphasis(bool twice)
    {
        // Next to two stars there may be one more: that of the italics it holds (**粗*斜***).
        var (s, inner, next, last) = twice ? (@"\*\*", ".", @"(?=\*?[^\s*])", @"(?<=[^\s*]\*?)") : (@"\*", @"[^*\n]", @"(?=[^\s*])", @"(?<=[^\s*])");
        return new Regex($@"(?<!\*)(?:(?<![\p{{L}}\p{{N}}]){s}|(?<!\p{{N}}){s}(?![{Closing}])|{s}(?![\p{{N}}{Closing}])){next}({inner}+?){last}(?:{s}(?![\p{{L}}\p{{N}}*])|(?<![{Opening}]){s}(?!\*))");
    }

    static readonly Regex Code = new(@"(?<!`)(`+)(?!`)(.+?)(?<!`)\1(?!`)");
    static readonly Regex Math = new(@"(?<![\\$])(\$\$?)(?=[^\s$])((?:\\.|[^$\\\n])+?)(?<=\S)\1(?![$\d])|\\\((?=\S)(.+?)\\\)");
    static readonly Regex Escape = new(@"\\([!-/:-@\[-`{-~])");
    static readonly Regex Link = new("""(!?\[)((?:\[[^\[\]\n]*\]|[^\[\]\n])*)\]\([ \t]*(<[^<>\n]*>|(?:\([^\s()]*\)|[^\s()])*)(?:[ \t]+(?:"[^"\n]*"|'[^'\n]*'))?[ \t]*\)""");
    static readonly Regex Url = new("""(<)?(https?://[^\s<>"'`|“”‘’，。、；：！？（）《》「」『』【】…\uFFFC]+)(>)?""");
    static readonly Regex Html = new(@"<(sub|sup|u|kbd|mark)>([^<>\n]+?)</\1>", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    static readonly (int Marks, Regex Pattern)[] Emphases =
    [
        (3, new(@"(?<!\*)\*\*\*(?=[^\s*])(.+?)(?<=[^\s*])\*\*\*(?!\*)")),
        (2, Emphasis(true)),
        (2, new(@"(?<![\p{L}\p{N}_])__(?=[^\s_])(.+?)(?<=[^\s_])__(?![\p{L}\p{N}_])")),
        (1, Emphasis(false)),
        (1, new(@"(?<![\p{L}\p{N}_])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![\p{L}\p{N}_])")),
        (2, new(@"(?<!~)~~(?=[^\s~])(.+?)(?<=[^\s~])~~(?!~)")),
        (2, new(@"(?<!=)(?:(?<![A-Za-z0-9_])==|==(?![A-Za-z0-9]))(?=[^\s=])(.+?)(?<=[^\s=])==(?!=)")),
    ];

    public static string Plain(string line)
    {
        // What is settled is taken out of what the rules after it look at (`text`); symbols are left out in the end (`hidden`).
        var text = new StringBuilder(line);
        var hidden = new bool[line.Length];
        void Take(int from, int to) { for (int k = from; k < to; k++) text[k] = '\uFFFC'; }
        void Hide(int from, int to) { for (int k = from; k < to; k++) hidden[k] = true; }
        void Around(Match m, int before, int after) { Hide(m.Index, m.Index + before); Hide(m.Index + m.Length - after, m.Index + m.Length); }

        foreach (Match m in Code.Matches(line)) { Around(m, m.Groups[1].Length, m.Groups[1].Length); Take(m.Index, m.Index + m.Length); }
        for (var m = Math.Match(text.ToString()); m.Success;)
        {
            var tex = m.Groups[2].Success ? m.Groups[2].Value : m.Groups[3].Value;
            int marks = m.Groups[1].Success ? m.Groups[1].Length : 2;
            // 价格 $5，另外 $x$: Chinese between two dollars is a sentence, not a formula.
            if (!tex.Contains('\\') && tex.Any(c => c is >= '\u3000' and <= '\u9fff' or >= '\uff00' and <= '\uffef' or '\uFFFC')) { m = Math.Match(text.ToString(), m.Index + marks); continue; }
            Around(m, marks, marks);
            Take(m.Index, m.Index + m.Length);
            m = Math.Match(text.ToString(), m.Index + m.Length);
        }
        foreach (Match m in Escape.Matches(text.ToString())) { Hide(m.Index, m.Index + 1); Take(m.Index, m.Index + 2); }
        List<(int From, int To)> links = [];
        foreach (Match m in Link.Matches(text.ToString()))
        {
            int to = m.Index + m.Length, label = m.Groups[2].Index, end = label + m.Groups[2].Length;
            // Without words there is nothing to show but the address.
            if (string.IsNullOrWhiteSpace(m.Groups[2].Value))
            {
                if (m.Groups[3].Length == 0) continue;
                Hide(m.Index, m.Groups[3].Index);
                Hide(m.Groups[3].Index + m.Groups[3].Length, to);
                Take(m.Index, to);
            }
            else { Hide(m.Index, label); Hide(end, to); Take(m.Index, label); Take(end, to); }
            links.Add((m.Index, to));
        }
        foreach (Match m in Url.Matches(text.ToString()))
        {
            if (links.Any(l => m.Index >= l.From && m.Index < l.To)) continue;
            if (m.Groups[1].Success && m.Groups[3].Success) { Around(m, 1, 1); Take(m.Index, m.Index + m.Length); }
            else Take(m.Groups[2].Index, m.Groups[2].Index + Trimmed(m.Groups[2].Value));
        }
        foreach (Match m in Html.Matches(text.ToString()))
        {
            int before = m.Groups[1].Length + 2;
            Around(m, before, before + 1);
            Take(m.Index, m.Index + before);
            Take(m.Index + m.Length - before - 1, m.Index + m.Length);
        }
        foreach (var (marks, pattern) in Emphases)
            foreach (Match m in pattern.Matches(text.ToString()))
            {
                Around(m, marks, marks);
                Take(m.Index, m.Index + marks);
                Take(m.Index + m.Length - marks, m.Index + m.Length);
            }
        return string.Concat(line.Where((_, k) => !hidden[k])).Trim();
    }

    /// <summary>How much of an address is it, without the punctuation of the sentence it stands in.</summary>
    static int Trimmed(string url)
    {
        for (; url.Length > 0;)
        {
            char last = url[^1];
            if (url.EndsWith("==", StringComparison.Ordinal)) url = url[..^2];
            else if (".,;:!?*_~".Contains(last) || (last == ')' && url.Count(c => c == ')') > url.Count(c => c == '(')) || (last == ']' && url.Count(c => c == ']') > url.Count(c => c == '['))) url = url[..^1];
            else break;
        }
        return url.Length;
    }
}

/// <summary>A note written in here while someone else (an agent, another window) wrote in it too: both changes are kept.
/// The same as merge.ts and TextMerge.swift; all run shared/markdown/merge-cases.json.</summary>
public static class TextMerge
{
    /// <summary><c>mine</c> and <c>theirs</c> both began as <c>base</c>. Where they changed the same words, mine stays.</summary>
    public static string Merged(string @base, string mine, string theirs)
    {
        if (mine == @base) return theirs;
        if (theirs == @base || theirs == mine) return mine;
        var a = Change(@base, mine);
        var b = Change(@base, theirs);
        var (first, second) = a.To <= b.From ? (a, b) : (b, a);
        if (first.To > second.From) return mine;
        var between = @base[first.To..second.From];
        // Both went on writing at the same place: on lines of their own.
        if (first.From == first.To && second.From == second.To && first.From == second.From && first.Text.Length > 0 && second.Text.Length > 0
            && !first.Text.EndsWith('\n') && !second.Text.StartsWith('\n')) between = "\n";
        return @base[..first.From] + first.Text + between + second.Text + @base[second.To..];
    }

    /// <summary>The one stretch of a that is something else in b.</summary>
    static (int From, int To, string Text) Change(string a, string b)
    {
        int shorter = System.Math.Min(a.Length, b.Length), head = 0, tail = 0;
        while (head < shorter && a[head] == b[head]) head++;
        // Never between the two halves of one character.
        if (head > 0 && char.IsHighSurrogate(a[head - 1])) head--;
        while (tail < shorter - head && a[a.Length - 1 - tail] == b[b.Length - 1 - tail]) tail++;
        if (tail > 0 && char.IsLowSurrogate(a[a.Length - tail])) tail--;
        return (head, a.Length - tail, b[head..(b.Length - tail)]);
    }
}

/// <summary>The text of a file that may not be UTF-8: Chinese editors save GBK, Notepad UTF-16. Read as UTF-8 regardless,
/// such a file would be saved back as question marks.</summary>
public static class TextFile
{
    static readonly Encoding Strict = new UTF8Encoding(false, throwOnInvalidBytes: true);
    static readonly Lazy<Encoding> Chinese = new(() => { Encoding.RegisterProvider(CodePagesEncodingProvider.Instance); return Encoding.GetEncoding("GB18030"); });

    public static string Read(string path) => Decode(System.IO.File.ReadAllBytes(path));

    public static string Decode(byte[] data)
    {
        if (data is [0xFF, 0xFE, ..]) return Encoding.Unicode.GetString(data, 2, data.Length - 2);
        if (data is [0xFE, 0xFF, ..]) return Encoding.BigEndianUnicode.GetString(data, 2, data.Length - 2);
        int start = data is [0xEF, 0xBB, 0xBF, ..] ? 3 : 0;
        try { return Strict.GetString(data, start, data.Length - start); }
        catch (DecoderFallbackException) { return Chinese.Value.GetString(data); }
    }
}
