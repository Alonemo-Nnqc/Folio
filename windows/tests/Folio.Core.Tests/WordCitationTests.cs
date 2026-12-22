using System.Text.Json;
using Folio.Core.Citation;
using Folio.Core.Word;

namespace Folio.Core.Tests;

public class WordCitationTests
{
    // CslRenderer spins up a citeproc-js engine, so share one across the tests in this class (xUnit runs them serially).
    internal static readonly CslRenderer Renderer = new();

    static CitationEntry ZhangArticle() => new("A", "zhang2026", new Metadata("Deep Learning for Materials")
    {
        Type = ItemType.JournalArticle,
        Authors = [new("Zhang", "Tengya"), new("Gao", "Feng")],
        Year = 2026,
        Source = "IEEE Transactions on Geoscience and Remote Sensing",
        Volume = "64",
        Pages = "1-14",
        Doi = "10.1109/tgrs.2026.1",
    });

    static CitationEntry LiArticle() => new("B", "li2024", new Metadata("Another Paper")
    {
        Type = ItemType.JournalArticle,
        Authors = [new("Li", "Wei")],
        Year = 2024,
        Source = "Nature",
        Volume = "10",
        Pages = "2-9",
    });

    static WordCitationItem Item(string id, WordCitationItemMode mode = WordCitationItemMode.Normal) => new() { Id = id, Mode = mode };

    static WordCitationCluster Cluster(string id, params WordCitationItem[] items) => new() { Id = id, Items = [.. items] };

    static void AssertRunsMatchPlain(WordFormattedText text)
    {
        Assert.NotEmpty(text.Runs);
        Assert.Equal(text.PlainText, string.Concat(text.Runs.Select(r => r.Text)));
        Assert.DoesNotContain("<", text.PlainText);
        Assert.DoesNotContain("&#", text.PlainText);
        Assert.DoesNotContain("</", text.PlainText);
    }

    [Fact]
    public void FormatsClustersInDocumentOrderAndCollectsItemCitations()
    {
        var request = new WordFormatRequest
        {
            Style = CitationStyle.Apa,
            IncludeBibliography = true,
            Clusters =
            [
                Cluster("c1", Item("A")),
                Cluster("c2", new WordCitationItem { Id = "A", Locator = "5", Label = "page" }, Item("B")),
            ],
        };
        var entryA = ZhangArticle();
        var entryB = LiArticle();
        var response = Renderer.FormatDocument(request, id => id == "A" ? entryA : id == "B" ? entryB : null);

        Assert.Equal(CitationStyle.Apa, response.Style);
        Assert.Equal(["c1", "c2"], response.Clusters.Select(c => c.Id));
        Assert.Equal("(Zhang & Gao, 2026)", response.Clusters[0].PlainText);
        Assert.Equal("(Li, 2024; Zhang & Gao, 2026, p. 5)", response.Clusters[1].PlainText);
        foreach (var cluster in response.Clusters) AssertRunsMatchPlain(new WordFormattedText { PlainText = cluster.PlainText, Runs = cluster.Runs });

        Assert.Equal(2, response.Items.Count);
        Assert.Equal("A", response.Items[0].ItemId);
        Assert.Equal(0, response.Items[0].Order);
        Assert.Equal(["(Zhang & Gao, 2026)", "(Li, 2024; Zhang & Gao, 2026, p. 5)"], response.Items[0].Citations);
        Assert.Equal("B", response.Items[1].ItemId);
        Assert.Equal(1, response.Items[1].Order);
        Assert.Equal(["(Li, 2024; Zhang & Gao, 2026, p. 5)"], response.Items[1].Citations);

        // APA sorts the bibliography alphabetically even though A was cited first.
        Assert.Equal(2, response.Bibliography.Count);
        Assert.StartsWith("Li, W. (2024). Another Paper.", response.Bibliography[0].PlainText);
        Assert.StartsWith("Zhang, T., & Gao, F. (2026). Deep Learning for Materials.", response.Bibliography[1].PlainText);
        foreach (var entry in response.Bibliography) AssertRunsMatchPlain(entry);
        Assert.Contains(response.Bibliography[0].Runs, r => r.Italic && r.Text.Contains("Nature"));
        Assert.Contains(response.Bibliography[1].Runs, r => r.Italic && r.Text.Contains("IEEE Transactions on Geoscience and Remote Sensing"));
    }

    [Theory]
    [InlineData(CitationStyle.Gbt7714, "[1]", "[2]", "[1]", true)]
    [InlineData(CitationStyle.Ieee, "[1]", "[2]", "[1]", false)]
    [InlineData(CitationStyle.Vancouver, "(1)", "(2)", "(1)", false)]
    [InlineData(CitationStyle.Nature, "1", "2", "1", true)]
    public void NumericStylesNumberByFirstAppearance(
        CitationStyle style, string first, string second, string repeat, bool superscript)
    {
        var response = Renderer.FormatDocument(new WordFormatRequest
        {
            Style = style,
            IncludeBibliography = true,
            Clusters = [Cluster("c1", Item("B")), Cluster("c2", Item("A")), Cluster("c3", Item("B"))],
        }, id => id == "A" ? ZhangArticle() : LiArticle());

        Assert.Equal(first, response.Clusters[0].PlainText);
        Assert.Equal(second, response.Clusters[1].PlainText);
        Assert.Equal(repeat, response.Clusters[2].PlainText);
        var firstCluster = response.Clusters[0];
        Assert.Equal(first, string.Concat(firstCluster.Runs.Select(r => r.Text)));
        Assert.Equal(superscript, firstCluster.Runs.Any(r => r.Superscript));
        if (superscript) Assert.Contains(firstCluster.Runs, r => r.Superscript && r.Text.Contains(first));

        // First-cited item comes first in a numeric bibliography.
        Assert.Equal(2, response.Bibliography.Count);
        var labelPrefix = style switch
        {
            CitationStyle.Gbt7714 or CitationStyle.Ieee => "[1]",
            _ => "1.",
        };
        Assert.StartsWith(labelPrefix, response.Bibliography[0].PlainText);
        Assert.Contains("Another Paper", response.Bibliography[0].PlainText);
        Assert.Contains("Deep Learning for Materials", response.Bibliography[1].PlainText);
        Assert.DoesNotContain("Deep Learning for Materials", response.Bibliography[0].PlainText);
        foreach (var entry in response.Bibliography) AssertRunsMatchPlain(entry);

        // A new document starts numbering from 1 again; a cached engine would leak the previous state.
        var secondDocument = Renderer.FormatDocument(new WordFormatRequest
        {
            Style = style,
            Clusters = [Cluster("c1", Item("A"))],
        }, id => zhangOnly(id));
        Assert.Equal(style == CitationStyle.Vancouver ? "(1)" : style == CitationStyle.Nature ? "1" : "[1]", secondDocument.Clusters[0].PlainText);
    }

    static CitationEntry? zhangOnly(string id) => id == "A" ? ZhangArticle() : null;

    [Theory]
    [MemberData(nameof(AllWordStyles))]
    public void EveryWordStyleFormatsClustersAndBibliography(CitationStyle style)
    {
        var response = Renderer.FormatDocument(new WordFormatRequest
        {
            Style = style,
            IncludeBibliography = true,
            Clusters =
            [
                Cluster("c1", Item("A")),
                Cluster("c2", new WordCitationItem { Id = "A", Locator = "5", Label = "page" }, Item("B")),
            ],
        }, id => id == "A" ? ZhangArticle() : LiArticle());

        Assert.Equal(style, response.Style);
        Assert.Equal(2, response.Clusters.Count);
        foreach (var cluster in response.Clusters)
        {
            Assert.False(string.IsNullOrWhiteSpace(cluster.PlainText));
            AssertRunsMatchPlain(new WordFormattedText { PlainText = cluster.PlainText, Runs = cluster.Runs });
        }
        Assert.Equal(2, response.Bibliography.Count);
        foreach (var entry in response.Bibliography)
        {
            Assert.False(string.IsNullOrWhiteSpace(entry.PlainText));
            AssertRunsMatchPlain(entry);
        }
        Assert.Equal([0, 1], response.Items.Select(i => i.Order));
    }

    public static TheoryData<CitationStyle> AllWordStyles()
    {
        var data = new TheoryData<CitationStyle>();
        foreach (var style in WordFields.Styles) data.Add(style);
        return data;
    }

    [Fact]
    public void WordStyleListExcludesBibtex()
    {
        Assert.Equal(8, WordFields.Styles.Length);
        Assert.DoesNotContain(CitationStyle.Bibtex, WordFields.Styles);
        Assert.Throws<ArgumentException>(() => Renderer.FormatDocument(new WordFormatRequest { Style = CitationStyle.Bibtex }));
    }

    [Fact]
    public void UsesFieldSnapshotWhenItemLeftLibraryAndPrefersLiveMetadata()
    {
        var snapshot = WordCitationItem.FromEntry(ZhangArticle());
        var request = new WordFormatRequest
        {
            Style = CitationStyle.Apa,
            IncludeBibliography = true,
            Clusters = [Cluster("c1", snapshot)],
        };

        var fromSnapshot = Renderer.FormatDocument(request);
        Assert.Equal("(Zhang & Gao, 2026)", fromSnapshot.Clusters[0].PlainText);
        Assert.Contains("Deep Learning for Materials", fromSnapshot.Bibliography[0].PlainText);

        var updated = ZhangArticle();
        updated.Metadata.Title = "Updated Materials Paper";
        var live = Renderer.FormatDocument(request, _ => updated);
        Assert.Contains("Updated Materials Paper", live.Bibliography[0].PlainText);
        Assert.DoesNotContain("Deep Learning for Materials", live.Bibliography[0].PlainText);

        var missing = Renderer.FormatDocument(new WordFormatRequest
        {
            Style = CitationStyle.Apa,
            IncludeBibliography = true,
            Clusters = [Cluster("c1", Item("missing"))],
        });
        Assert.Equal("", missing.Clusters[0].PlainText);
        Assert.Empty(missing.Clusters[0].Runs);
        Assert.Empty(missing.Items);
        Assert.Empty(missing.Bibliography);
    }

    [Fact]
    public void SupportsItemModifiersLocatorsAndPrefixSuffix()
    {
        var response = Renderer.FormatDocument(new WordFormatRequest
        {
            Style = CitationStyle.Apa,
            Clusters =
            [
                Cluster("suppress", Item("A", WordCitationItemMode.SuppressAuthor)),
                Cluster("author", Item("A", WordCitationItemMode.AuthorOnly)),
                Cluster("prefix", new WordCitationItem { Id = "A", Prefix = "see " }),
                Cluster("locator", new WordCitationItem { Id = "B", Locator = "12", Label = "page", Prefix = "e.g., " }),
                Cluster("suffix", new WordCitationItem { Id = "B", Suffix = " and following" }),
            ],
        }, id => id == "A" ? ZhangArticle() : LiArticle());

        Assert.Equal("(2026)", response.Clusters[0].PlainText);
        Assert.Equal("Zhang & Gao", response.Clusters[1].PlainText);
        Assert.Equal("(see Zhang & Gao, 2026)", response.Clusters[2].PlainText);
        Assert.Equal("(e.g., Li, 2024, p. 12)", response.Clusters[3].PlainText);
        Assert.Contains("and following", response.Clusters[4].PlainText);
        foreach (var cluster in response.Clusters) AssertRunsMatchPlain(new WordFormattedText { PlainText = cluster.PlainText, Runs = cluster.Runs });
    }

    [Fact]
    public void CitationFieldCodeRoundTripsTheWholeCluster()
    {
        var item = WordCitationItem.FromEntry(ZhangArticle());
        item.Locator = "5";
        item.Label = "page";
        item.Prefix = "see ";
        item.Suffix = " for details";
        item.Mode = WordCitationItemMode.SuppressAuthor;
        var cluster = Cluster("field-1", item, new WordCitationItem { Id = "B", Key = "li2024" });

        var instruction = WordFields.CitationInstruction(cluster);
        Assert.StartsWith(WordFields.CitationInstructionPrefix + " ", instruction);
        Assert.Contains("\"v\":1", instruction);
        Assert.Contains("\"itemData\":", instruction);
        Assert.True(WordFields.IsCitation(instruction));
        Assert.True(WordFields.IsFolioField(instruction));
        Assert.False(WordFields.IsBibliography(instruction));
        Assert.True(WordFields.TryParseCitation(instruction, out var parsed));
        Assert.NotNull(parsed);
        Assert.Equal("field-1", parsed!.Id);
        Assert.Equal(2, parsed.Items.Count);
        Assert.Equal("A", parsed.Items[0].Id);
        Assert.Equal("zhang2026", parsed.Items[0].Key);
        Assert.Equal("5", parsed.Items[0].Locator);
        Assert.Equal("page", parsed.Items[0].Label);
        Assert.Equal("see ", parsed.Items[0].Prefix);
        Assert.Equal(" for details", parsed.Items[0].Suffix);
        Assert.Equal(WordCitationItemMode.SuppressAuthor, parsed.Items[0].Mode);
        Assert.Equal("Deep Learning for Materials", parsed.Items[0].ItemData!["title"]!.ToString());
        Assert.Equal("B", parsed.Items[1].Id);
        Assert.Equal("li2024", parsed.Items[1].Key);
        Assert.Null(parsed.Items[1].ItemData);
        Assert.True(WordFields.TryParseCitation("  " + instruction + "  ", out var trimmed));
        Assert.Equal("field-1", trimmed!.Id);
    }

    [Fact]
    public void NonFolioAndMalformedFieldCodesAreRejected()
    {
        Assert.False(WordFields.IsFolioField("ADDIN ZOTERO_ITEM CSL_CITATION {\"citationItems\":[]}"));
        Assert.False(WordFields.IsFolioField("PAGE"));
        Assert.False(WordFields.IsFolioField(null));
        Assert.True(WordFields.IsCitation("ADDIN FOLIO_CITATION {\"v\":1,\"id\":\"x\"}"));
        Assert.False(WordFields.IsCitation("ADDIN FOLIO_CITATION_EXTRA {}"));
        Assert.False(WordFields.TryParseCitation("ADDIN FOLIO_CITATION not json", out _));
        Assert.True(WordFields.TryParseCitation("ADDIN FOLIO_CITATION {}", out var empty));
        Assert.NotNull(empty);
        Assert.Empty(empty!.Items);
        Assert.True(WordFields.IsBibliography(WordFields.BibliographyInstruction));
        Assert.True(WordFields.TryParseBibliography("  " + WordFields.BibliographyInstruction + " ", out var bibliography));
        Assert.True(bibliography);
        Assert.False(WordFields.TryParseBibliography(WordFields.CitationInstruction(Cluster("x", Item("A"))), out _));
    }

    [Fact]
    public void WordJsonUsesTheDocumentedCamelCaseContract()
    {
        var request = new WordFormatRequest
        {
            Style = CitationStyle.Gbt7714,
            IncludeBibliography = true,
            Clusters = [Cluster("c1", new WordCitationItem { Id = "A", Mode = WordCitationItemMode.AuthorOnly })],
        };
        var json = JsonSerializer.Serialize(request, WordJson.Options);
        Assert.Contains("\"style\":\"gbt7714\"", json);
        Assert.Contains("\"includeBibliography\":true", json);
        Assert.Contains("\"mode\":\"authorOnly\"", json);
        var roundTrip = JsonSerializer.Deserialize<WordFormatRequest>(json, WordJson.Options)!;
        Assert.Equal(CitationStyle.Gbt7714, roundTrip.Style);
        Assert.Equal(WordCitationItemMode.AuthorOnly, roundTrip.Clusters[0].Items[0].Mode);
    }

    [Fact]
    public void HtmlConvertsToStyledRunsWithoutLosingSpacingBetweenBibliographyBlocks()
    {
        var inline = WordHtmlText.ParseInline("(Zhang &#38; Gao, <i>2026</i>) <sup>[1]</sup><sub>x</sub><b>bold</b>");
        Assert.Equal("(Zhang & Gao, 2026) [1]xbold", inline.PlainText);
        Assert.Equal(inline.PlainText, string.Concat(inline.Runs.Select(r => r.Text)));
        Assert.Contains(inline.Runs, r => r.Italic && r.Text == "2026");
        Assert.Contains(inline.Runs, r => r.Superscript && r.Text == "[1]");
        Assert.Contains(inline.Runs, r => r.Subscript && r.Text == "x");
        Assert.Contains(inline.Runs, r => r.Bold && r.Text == "bold");

        var smallCaps = WordHtmlText.ParseInline("<span style=\"font-variant:small-caps;\">Smith</span>");
        Assert.Equal("Smith", smallCaps.PlainText);
        Assert.True(smallCaps.Runs[0].SmallCaps);

        var entry = WordHtmlText.ParseBibliographyEntry("""
              <div class="csl-entry">
                <div class="csl-left-margin">[1]</div><div class="csl-right-inline">Zhang, T. <i>Deep Learning</i>. <i>IEEE Transactions</i>, 64, 1–14.</div>
              </div>
            """);
        Assert.Equal("[1] Zhang, T. Deep Learning. IEEE Transactions, 64, 1–14.", entry.PlainText);
        Assert.Contains(entry.Runs, r => r.Italic && r.Text == "Deep Learning");
        Assert.Contains(entry.Runs, r => r.Italic && r.Text == "IEEE Transactions");

        var singleDiv = WordHtmlText.ParseBibliographyEntry("  <div class=\"csl-entry\">Li, W. Another Paper.</div>\n");
        Assert.Equal("Li, W. Another Paper.", singleDiv.PlainText);
        Assert.Empty(WordHtmlText.ParseInline("   ").Runs);
    }
}
