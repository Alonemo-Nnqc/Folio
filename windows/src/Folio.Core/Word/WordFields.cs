using System.Text.Json;
using Folio.Core.Citation;

namespace Folio.Core.Word;

/// <summary>
/// Word field instructions and document properties the add-in reads and writes. Citation fields store their items as
/// JSON after <c>ADDIN FOLIO_CITATION</c>; bibliography fields only mark where the bibliography goes.
/// </summary>
public static class WordFields
{
    public const string CitationInstructionPrefix = "ADDIN FOLIO_CITATION";
    public const string BibliographyInstructionPrefix = "ADDIN FOLIO_BIBLIOGRAPHY";
    public const string BibliographyInstruction = "ADDIN FOLIO_BIBLIOGRAPHY {\"v\":1}";

    /// <summary>Custom document property holding the session id shared with Folio.</summary>
    public const string SessionProperty = "FOLIO_SESSION_ID";

    /// <summary>Custom document property holding the document's CSL style raw name.</summary>
    public const string StyleProperty = "FOLIO_CITATION_STYLE";

    /// <summary>CSL styles a Word document can use; BibTeX is an export format, not an in-text style.</summary>
    public static readonly CitationStyle[] Styles = CitationStyles.All.Where(s => s != CitationStyle.Bibtex).ToArray();

    public static string CitationInstruction(WordCitationCluster cluster) =>
        CitationInstructionPrefix + " " + JsonSerializer.Serialize(cluster, WordJson.Options);

    public static bool IsCitation(string? instruction) => Match(instruction, CitationInstructionPrefix);

    public static bool IsBibliography(string? instruction) => Match(instruction, BibliographyInstructionPrefix);

    public static bool IsFolioField(string? instruction) => IsCitation(instruction) || IsBibliography(instruction);

    public static bool TryParseCitation(string? instruction, out WordCitationCluster? cluster)
    {
        cluster = null;
        if (!Match(instruction, CitationInstructionPrefix)) return false;
        if (JsonAfterPrefix(instruction!, CitationInstructionPrefix) is not { } json) return false;
        try
        {
            cluster = JsonSerializer.Deserialize<WordCitationCluster>(json, WordJson.Options);
            return cluster != null;
        }
        catch (JsonException) { return false; }
        catch (NotSupportedException) { return false; }
    }

    public static bool TryParseBibliography(string? instruction, out bool isFolioBibliography)
    {
        isFolioBibliography = Match(instruction, BibliographyInstructionPrefix);
        return isFolioBibliography;
    }

    static bool Match(string? instruction, string prefix)
    {
        if (instruction == null) return false;
        var text = instruction.TrimStart();
        if (!text.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return false;
        return text.Length == prefix.Length || char.IsWhiteSpace(text[prefix.Length]);
    }

    static string? JsonAfterPrefix(string instruction, string prefix)
    {
        var text = instruction.Trim();
        var rest = text[prefix.Length..].Trim();
        if (rest.Length < 2 || rest[0] != '{' || rest[^1] != '}') return null;
        return rest;
    }
}
