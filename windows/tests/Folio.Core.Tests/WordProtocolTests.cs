using System.Text.Json;
using Folio.Core.Citation;
using Folio.Core.Word;

namespace Folio.Core.Tests;

public class WordProtocolTests
{
    // Its own renderer: the tests of WordCitationTests run at the same time and a CslRenderer's citeproc engine is not shared.
    static readonly CslRenderer Renderer = new();

    static CitationEntry ZhangArticle(int year = 2026) => new("A", "zhang2026", new Metadata("Deep Learning for Materials")
    {
        Type = ItemType.JournalArticle,
        Authors = [new("Zhang", "Tengya"), new("Gao", "Feng")],
        Year = year,
        Source = "IEEE Transactions on Geoscience and Remote Sensing",
        Volume = "64",
        Pages = "1-14",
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

    static CitationEntry? Resolve(string id) => id switch { "A" => ZhangArticle(), "B" => LiArticle(), _ => null };

    static WordCitationCluster Cluster(string id, params string[] itemIds) => new()
    {
        Id = id,
        Items = itemIds.Select(id => new WordCitationItem { Id = id }).ToList(),
    };

    [Fact]
    public void SyncFormatsFieldsByIndexAndReportsItems()
    {
        var request = new WordSyncRequest
        {
            SessionId = "s1",
            DocumentName = "paper.docx",
            Style = CitationStyle.Apa,
            IncludeBibliography = true,
            Clusters =
            [
                new WordFieldCluster { FieldIndex = 2, Instruction = WordFields.CitationInstruction(Cluster("c1", "A")) },
                new WordFieldCluster { FieldIndex = 5, Instruction = WordFields.CitationInstruction(Cluster("c2", "B")) },
            ],
        };
        var response = WordDocumentSync.Format(request, Renderer, Resolve, CitationStyle.Gbt7714);

        Assert.True(response.Ok);
        Assert.Equal(CitationStyle.Apa, response.Style);
        Assert.Equal("s1", response.SessionId);
        Assert.Equal("paper.docx", response.DocumentName);
        Assert.Equal([2, 5], response.Clusters.Select(c => c.FieldIndex));
        Assert.Equal(["c1", "c2"], response.Clusters.Select(c => c.ClusterId));
        Assert.Equal("(Zhang & Gao, 2026)", response.Clusters[0].PlainText);
        Assert.Equal("(Li, 2024)", response.Clusters[1].PlainText);
        Assert.Equal(string.Concat(response.Clusters[0].Runs.Select(r => r.Text)), response.Clusters[0].PlainText);

        Assert.Equal(2, response.Bibliography.Count);
        Assert.StartsWith("Li, W. (2024). Another Paper.", response.Bibliography[0].PlainText);
        Assert.StartsWith("Zhang, T., & Gao, F. (2026). Deep Learning for Materials.", response.Bibliography[1].PlainText);

        Assert.Equal(["A", "B"], response.Items.Select(i => i.ItemId));
        Assert.Equal(["(Zhang & Gao, 2026)"], response.Items[0].Citations);
    }

    [Fact]
    public void SyncFallsBackToDefaultStyleAndSkipsMalformedFields()
    {
        var request = new WordSyncRequest
        {
            SessionId = "s1",
            DocumentName = "paper.docx",
            Style = null,
            Clusters =
            [
                new WordFieldCluster { FieldIndex = 1, Instruction = "ADDIN FOLIO_CITATION {not json" },
                new WordFieldCluster { FieldIndex = 2, Instruction = "ADDIN FOLIO_CITATION {}" },
                new WordFieldCluster { FieldIndex = 3, Instruction = "ADDIN FOLIO_BIBLIOGRAPHY {\"v\":1}" },
                new WordFieldCluster { FieldIndex = 7, Instruction = WordFields.CitationInstruction(Cluster("c1", "A")) },
            ],
        };
        var response = WordDocumentSync.Format(request, Renderer, Resolve, CitationStyle.Gbt7714);

        Assert.Equal(CitationStyle.Gbt7714, response.Style);
        var cluster = Assert.Single(response.Clusters);
        Assert.Equal(7, cluster.FieldIndex);
        Assert.Equal("c1", cluster.ClusterId);
        Assert.Equal("[1]", cluster.PlainText);
        Assert.Contains(cluster.Runs, r => r.Superscript && r.Text.Contains("[1]"));
        Assert.Empty(response.Bibliography);
    }

    [Fact]
    public void SyncNeverUsesBibtexAndTreatsNullStyleWithBibtexDefaultAsGbt7714()
    {
        var request = new WordSyncRequest
        {
            SessionId = "s1",
            DocumentName = "paper.docx",
            Style = CitationStyle.Bibtex,
            Clusters = [new WordFieldCluster { FieldIndex = 1, Instruction = WordFields.CitationInstruction(Cluster("c1", "A")) }],
        };
        var response = WordDocumentSync.Format(request, Renderer, Resolve, CitationStyle.Apa);
        Assert.Equal(CitationStyle.Apa, response.Style);

        var fallback = WordDocumentSync.Format(request, Renderer, Resolve, CitationStyle.Bibtex);
        Assert.Equal(CitationStyle.Gbt7714, fallback.Style);
    }

    [Fact]
    public void SyncUsesLiveLibraryMetadataBeforeFieldSnapshot()
    {
        var snapshotCluster = new WordCitationCluster
        {
            Id = "c1",
            Items = [WordCitationItem.FromEntry(ZhangArticle(year: 2020))],
        };
        var instruction = WordFields.CitationInstruction(snapshotCluster);

        var live = WordDocumentSync.Format(new WordSyncRequest
        {
            SessionId = "s1",
            Style = CitationStyle.Apa,
            Clusters = [new WordFieldCluster { FieldIndex = 1, Instruction = instruction }],
        }, Renderer, Resolve, CitationStyle.Apa);
        Assert.Equal("(Zhang & Gao, 2026)", live.Clusters[0].PlainText);

        var fallback = WordDocumentSync.Format(new WordSyncRequest
        {
            SessionId = "s1",
            Style = CitationStyle.Apa,
            Clusters = [new WordFieldCluster { FieldIndex = 1, Instruction = instruction }],
        }, Renderer, _ => null, CitationStyle.Apa);
        Assert.Equal("(Zhang & Gao, 2020)", fallback.Clusters[0].PlainText);
    }

    [Fact]
    public void QuickCiteCreatesClusterAndSkipsUnknownItems()
    {
        var response = WordDocumentSync.BuildQuickCite(new WordQuickCiteRequest { ItemIds = ["A", "missing", "A"] }, Resolve);

        Assert.True(response.Ok);
        Assert.Null(response.Error);
        Assert.True(WordFields.TryParseCitation(response.Instruction, out var cluster));
        Assert.NotNull(cluster);
        Assert.Equal(1, cluster!.Items.Count);
        Assert.Equal("A", cluster.Items[0].Id);
        Assert.NotNull(cluster.Items[0].ItemData);
        Assert.Contains("Deep Learning for Materials", cluster.Items[0].ItemData!.ToJsonString());
    }

    [Fact]
    public void QuickCiteAppendsToExistingClusterWithoutDuplicates()
    {
        var existing = WordFields.CitationInstruction(Cluster("c9", "A"));
        var response = WordDocumentSync.BuildQuickCite(new WordQuickCiteRequest
        {
            ExistingInstruction = existing,
            ItemIds = ["A", "B"],
        }, Resolve);

        Assert.True(response.Ok);
        Assert.True(WordFields.TryParseCitation(response.Instruction, out var cluster));
        Assert.Equal("c9", cluster!.Id);
        Assert.Equal(["A", "B"], cluster.Items.Select(i => i.Id));
        Assert.Contains("Another Paper", cluster.Items[1].ItemData!.ToJsonString());

        // A malformed existing instruction starts a fresh cluster instead of failing.
        var fresh = WordDocumentSync.BuildQuickCite(new WordQuickCiteRequest
        {
            ExistingInstruction = "ADDIN FOLIO_CITATION {broken",
            ItemIds = ["B"],
        }, Resolve);
        Assert.True(fresh.Ok);
        Assert.True(WordFields.TryParseCitation(fresh.Instruction, out var freshCluster));
        Assert.NotEqual("c9", freshCluster!.Id);
        Assert.Equal(["B"], freshCluster.Items.Select(i => i.Id));
    }

    [Fact]
    public void QuickCiteRejectsWhenNothingResolves()
    {
        var response = WordDocumentSync.BuildQuickCite(new WordQuickCiteRequest { ItemIds = ["missing"] }, Resolve);
        Assert.False(response.Ok);
        Assert.False(string.IsNullOrWhiteSpace(response.Error));
        Assert.Null(response.Instruction);
    }

    [Fact]
    public void JsonUsesTheDocumentedCamelCaseContract()
    {
        var command = new WordCommand
        {
            Id = "cmd1",
            Type = WordCommandTypes.SetStyle,
            Style = CitationStyle.Apa,
            ItemIds = ["A"],
        };
        var json = JsonSerializer.Serialize(command, WordJson.Options);
        Assert.Contains("\"type\":\"setStyle\"", json);
        Assert.Contains("\"style\":\"apa\"", json);
        Assert.Contains("\"itemIds\":[\"A\"]", json);

        var request = JsonSerializer.Deserialize<WordSyncRequest>("""
            {"sessionId":"s1","documentName":"paper.docx","style":"apa","clusters":[{"fieldIndex":3,"instruction":"ADDIN FOLIO_CITATION {}"}],"includeBibliography":true}
            """, WordJson.Options);
        Assert.NotNull(request);
        Assert.Equal("s1", request!.SessionId);
        Assert.Equal("paper.docx", request.DocumentName);
        Assert.Equal(CitationStyle.Apa, request.Style);
        Assert.True(request.IncludeBibliography);
        Assert.Equal(3, Assert.Single(request.Clusters).FieldIndex);

        var snapshot = new WordSessionSnapshot { SessionId = "s1", DocumentName = "paper.docx", Style = CitationStyle.Ieee };
        var snapshotJson = JsonSerializer.Serialize(snapshot, WordJson.Options);
        Assert.Contains("\"style\":\"ieee\"", snapshotJson);
        Assert.DoesNotContain("createdAt", snapshotJson);
    }

    [Fact]
    public void SessionStoreTracksDocumentsActiveAndRemovals()
    {
        var store = new WordSessionStore();
        int changes = 0;
        store.Changed += () => changes++;

        var first = store.Upsert("s1", "one.docx", CitationStyle.Apa,
            [new WordItemCitations { ItemId = "A", Order = 0, Citations = ["(Zhang & Gao, 2026)"] }]);
        Assert.Equal(1, changes);
        Assert.False(first.Active);
        Assert.Equal("s1", Assert.Single(store.Sessions).SessionId);

        store.SetActive("s1");
        Assert.Equal(2, changes);
        Assert.Equal("s1", store.ActiveSessionId);
        Assert.True(store.For("s1")!.Active);

        // Identical content is not a change.
        store.Upsert("s1", "one.docx", CitationStyle.Apa,
            [new WordItemCitations { ItemId = "A", Order = 0, Citations = ["(Zhang & Gao, 2026)"] }]);
        Assert.Equal(2, changes);

        // A new citation in the same document is a change.
        store.Upsert("s1", "one.docx", CitationStyle.Apa,
            [new WordItemCitations { ItemId = "A", Order = 0, Citations = ["(Zhang & Gao, 2026)"] },
             new WordItemCitations { ItemId = "B", Order = 1, Citations = ["(Li, 2024)"] }]);
        Assert.Equal(3, changes);

        store.Upsert("s2", "two.docx", CitationStyle.Gbt7714, []);
        Assert.Equal(4, changes);
        Assert.Equal(["s1", "s2"], store.Sessions.Select(s => s.SessionId));

        store.SetActive("s2");
        Assert.Equal(5, changes);
        Assert.Equal("s2", store.ActiveSessionId);
        Assert.False(store.For("s1")!.Active);
        Assert.True(store.For("s2")!.Active);

        Assert.True(store.Remove("s2"));
        Assert.Equal(6, changes);
        Assert.Null(store.ActiveSessionId);
        Assert.Null(store.For("s2"));
        Assert.False(store.Remove("missing"));
        Assert.False(store.Remove("s2"));
        Assert.Equal(6, changes);

        // Callers get copies and cannot mutate the stored snapshot.
        var copy = store.For("s1")!;
        copy.Items.Clear();
        Assert.Equal(2, store.For("s1")!.Items.Count);

        store.Clear();
        Assert.Equal(7, changes);
        Assert.Empty(store.Sessions);
        store.Clear();
        Assert.Equal(7, changes);
    }
}
