using System.Text;
using System.Text.RegularExpressions;

namespace Folio.Core;

/// <summary>The full-text index and Chinese or Japanese. SQLite's tokenizer takes everything between two spaces or marks for
/// one word: of a sentence of Chinese only its first characters could be found. Its characters go into the index one by one,
/// and what is searched for is looked up as characters that follow each other. macOS does the same (FulltextTerms.swift): the
/// two share libraries.</summary>
public static partial class FulltextTerms
{
    /// <summary>Written without spaces between its words.</summary>
    static bool IsUnspaced(Rune r) => r.Value is 0x3005 or 0x3007 or >= 0x3040 and <= 0x30FF or >= 0x3400 and <= 0x4DBF or >= 0x4E00 and <= 0x9FFF
        or >= 0xF900 and <= 0xFAFF or >= 0x20000 and <= 0x3FFFF;

    public static bool HasUnspaced(string text) => text.EnumerateRunes().Any(IsUnspaced);

    /// <summary>A Kangxi radical, which some PDFs have for the character that looks the same.</summary>
    static bool IsRadical(Rune r) => r.Value is >= 0x2F00 and <= 0x2FD5;

    static bool IsWordy(Rune r) => Rune.IsLetterOrDigit(r) || Rune.IsNumber(r);

    /// <summary>Text as it goes into the index: a space between a character of Chinese and the character or word beside it.</summary>
    public static string Indexed(string text)
    {
        if (!text.EnumerateRunes().Any(r => IsUnspaced(r) || IsRadical(r))) return text;
        var result = new StringBuilder(text.Length * 2);
        Rune? last = null;
        foreach (var drawn in text.EnumerateRunes())
        {
            var rune = IsRadical(drawn) ? drawn.ToString().Normalize(NormalizationForm.FormKC).EnumerateRunes().First() : drawn;
            if (last is { } before && (IsUnspaced(before) || IsUnspaced(rune)) && IsWordy(before) && IsWordy(rune)) result.Append(' ');
            result.Append(rune.ToString());
            last = rune;
        }
        return result.ToString();
    }

    /// <summary>What the index is asked for: words that begin as the words of query do, characters of Chinese in their order.
    /// Null when it has only punctuation.</summary>
    public static string? Expression(string query, string joiner)
    {
        var terms = SearchMatcher.Tokens(query).Select(Indexed).Where(t => t.EnumerateRunes().Any(IsWordy)).ToList();
        return terms.Count == 0 ? null : string.Join(joiner, terms.Select(t => $"\"{t.Replace("\"", "\"\"")}\"*"));
    }

    const string Unspaced = @"(?:[\u3000-\u30FF\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF\uFF01-\uFF65…]|[\uD840-\uD8BF][\uDC00-\uDFFF])";

    [GeneratedRegex($@"(?<={Unspaced}[«»]?)\s(?=[«»]?{Unspaced})")]
    private static partial Regex Gap();

    /// <summary>An excerpt from the index as it is read: no spaces inside Chinese.</summary>
    public static string Shown(string excerpt) => Gap().Replace(Regex.Replace(excerpt, @"\s+", " "), "");
}
