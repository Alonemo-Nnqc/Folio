using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using Folio.Core.Citation;

namespace Folio.Core.Word;

/// <summary>JSON settings shared by the Word add-in protocol and the field payloads stored inside Word fields.</summary>
public static class WordJson
{
    public static readonly JsonSerializerOptions Options = new(JsonSerializerDefaults.Web)
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase) },
    };
}

/// <summary>How a citation item appears in a cluster, beyond the usual author–date/number form.</summary>
public enum WordCitationItemMode
{
    Normal,
    AuthorOnly,
    SuppressAuthor,
}

/// <summary>One cited item inside a Word citation cluster. The CSL snapshot keeps the field readable by itself when the
/// library item is later deleted or the document is moved to another computer.</summary>
public sealed class WordCitationItem
{
    [JsonPropertyName("id")]
    public string Id { get; set; } = "";

    [JsonPropertyName("key")]
    public string? Key { get; set; }

    [JsonPropertyName("locator")]
    public string? Locator { get; set; }

    /// <summary>CSL locator label ("page", "chapter", "figure" …); page when empty.</summary>
    [JsonPropertyName("label")]
    public string? Label { get; set; }

    [JsonPropertyName("prefix")]
    public string? Prefix { get; set; }

    [JsonPropertyName("suffix")]
    public string? Suffix { get; set; }

    [JsonPropertyName("mode")]
    public WordCitationItemMode Mode { get; set; } = WordCitationItemMode.Normal;

    /// <summary>The item's CSL-JSON snapshot, as citeproc-js consumes it.</summary>
    [JsonPropertyName("itemData")]
    public JsonObject? ItemData { get; set; }

    public static WordCitationItem FromEntry(CitationEntry entry) => new()
    {
        Id = entry.Id,
        Key = entry.CitationKey,
        ItemData = CslJsonMapper.CslJson(entry.Id, entry.Metadata),
    };
}

/// <summary>One in-text citation cluster, also the payload of a FOLIO_CITATION field.</summary>
public sealed class WordCitationCluster
{
    [JsonPropertyName("v")]
    public int Version { get; set; } = 1;

    [JsonPropertyName("id")]
    public string Id { get; set; } = "";

    [JsonPropertyName("items")]
    public List<WordCitationItem> Items { get; set; } = [];
}

public sealed class WordFormatRequest
{
    public CitationStyle Style { get; set; } = CitationStyle.Gbt7714;

    /// <summary>Clusters in document order; numeric numbering and author–date disambiguation follow this order.</summary>
    public List<WordCitationCluster> Clusters { get; set; } = [];

    /// <summary>Whether to format bibliography entries as well.</summary>
    public bool IncludeBibliography { get; set; }
}

public sealed class WordFormatResponse
{
    public CitationStyle Style { get; set; }

    /// <summary>One result per requested cluster, in the same order.</summary>
    public List<WordClusterResult> Clusters { get; set; } = [];

    public List<WordFormattedText> Bibliography { get; set; } = [];

    /// <summary>Cited items in first-appearance order, with the formatted citation text of each occurrence.</summary>
    public List<WordItemCitations> Items { get; set; } = [];
}

public sealed class WordClusterResult
{
    public string Id { get; set; } = "";
    public string PlainText { get; set; } = "";
    public List<WordTextRun> Runs { get; set; } = [];
}

/// <summary>Formatted text split into runs carrying the inline styling Word applies to a field result.</summary>
public sealed class WordFormattedText
{
    public string PlainText { get; set; } = "";
    public List<WordTextRun> Runs { get; set; } = [];
}

public sealed class WordTextRun
{
    public string Text { get; set; } = "";
    public bool Italic { get; set; }
    public bool Bold { get; set; }
    public bool Superscript { get; set; }
    public bool Subscript { get; set; }
    public bool SmallCaps { get; set; }
}

public sealed class WordItemCitations
{
    public string ItemId { get; set; } = "";

    /// <summary>Zero-based position of the first appearance in the document.</summary>
    public int Order { get; set; }

    public List<string> Citations { get; set; } = [];
}
