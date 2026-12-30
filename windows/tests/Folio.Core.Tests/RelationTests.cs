using System.Net;
using System.Text;
using Folio.Core.Retrieval;

namespace Folio.Core.Tests;

/// <summary>References and related papers (the macOS RelationTests and CitationNetworkTests).</summary>
public sealed class RelationTests : IDisposable
{
    readonly string _folder = Directory.CreateTempSubdirectory("folio-relation-tests-").FullName;

    public void Dispose() { try { Directory.Delete(_folder, true); } catch (IOException) { } }

    static string Paper(Library library, string title, string? doi = null) =>
        Assert.IsType<CreateOutcome.Created>(library.CreateItem(new Metadata(title) { Doi = doi })).ItemId;

    string Loose(Library library, string text)
    {
        var path = Path.Combine(_folder, $"{Guid.NewGuid():N}.pdf");
        File.WriteAllText(path, text);
        return Assert.IsType<ImportOutcome.Imported>(library.ImportFiles([path])[0]).ItemId;
    }

    [Fact]
    public void ReferencesAreListedUnderThePaperAndKnowWhoCitesThem()
    {
        using var library = Library.Temporary();
        string paper = Paper(library, "Paper"), a = Paper(library, "A"), b = Paper(library, "B");
        Assert.Equal([a, b], library.Link(paper, [a, b, paper], RelationKind.Reference));
        Assert.Empty(library.Link(paper, [a], RelationKind.Reference));
        Assert.Equal([b], library.Link(a, [b], RelationKind.Related));
        Assert.Empty(library.Link(b, [a], RelationKind.Related));
        var s = library.Snapshot();
        Assert.Equal([a, b], s.References[paper]);
        Assert.Equal([paper], s.ReferencedBy[a]);
        Assert.Equal([b], s.Related[a]);
        Assert.Equal([a], s.Related[b]);

        library.Unlink(b, [a], RelationKind.Related);
        library.Unlink(paper, [b], RelationKind.Reference);
        s = library.Snapshot();
        Assert.True(s.Related.Count == 0 && s.Items.ContainsKey(b));
        Assert.Equal([a], s.References[paper]);
    }

    [Fact]
    public void TheTrashHidesALinkAndRestoringBringsItBack()
    {
        using var library = Library.Temporary();
        string paper = Paper(library, "Paper"), a = Paper(library, "A");
        library.Link(paper, [a], RelationKind.Reference);
        library.TrashItems([a]);
        Assert.Empty(library.Snapshot().References);
        library.RestoreItems([a]);
        Assert.Equal([a], library.Snapshot().References[paper]);
        library.TrashItems([a]);
        library.PurgeItems([a]);
        Assert.Empty(library.Snapshot().References);
    }

    /// <summary>A reference's PDF imported, then found to be a paper the library has: that paper is the reference, whatever is done with the PDF.</summary>
    [Theory, InlineData(true), InlineData(false)]
    public void AReferenceFoundToBeAKnownPaperIsThatPaper(bool keepFile)
    {
        using var library = Library.Temporary();
        string paper = Paper(library, "Paper"), known = Paper(library, "Known", "10.1/k"), loose = Loose(library, "another copy");
        library.Link(paper, [loose, known], RelationKind.Reference);
        if (keepFile) library.MergeStandalone(loose, known, false); else library.DiscardStandalone(loose, known);
        var s = library.Snapshot();
        Assert.Equal([known], s.References[paper]);
        Assert.False(s.Items.ContainsKey(loose));
    }

    [Fact]
    public void APaperAddedAsItsOwnReferenceDoesNotCiteItself()
    {
        using var library = Library.Temporary();
        string paper = Paper(library, "Paper"), loose = Loose(library, "a copy of it");
        library.Link(paper, [loose], RelationKind.Reference);
        library.DiscardStandalone(loose, paper);
        Assert.Empty(library.Snapshot().References);
    }

    [Fact]
    public void ManyReferencesShareASubgroup()
    {
        using var library = Library.Temporary();
        Assert.Null(library.GroupForReferences("参考文献", null));
        var parent = library.CreateGroup("课题");
        var made = library.GroupForReferences("参考文献", parent.Id);
        Assert.Equal(made, library.GroupForReferences("参考文献", parent.Id));
        Assert.NotEqual(parent.Id, made);
        Assert.Equal(made, library.GroupForReferences("参考文献", made));
        while (library.Snapshot().GroupDepth(parent.Id) < LibraryGroup.MaximumDepth) parent = library.CreateGroup("下级", parent.Id);
        Assert.Equal(parent.Id, library.GroupForReferences("参考文献", parent.Id));
    }

    [Fact]
    public void LinksTravelInAPackage()
    {
        using var from = Library.Temporary();
        using var to = Library.Temporary();
        string paper = Paper(from, "Paper"), a = Paper(from, "A", "10.1/a"), b = Paper(from, "B"), here = Paper(to, "A", "10.1/a");
        from.Link(paper, [a], RelationKind.Reference);
        from.Link(b, [a], RelationKind.Related);
        var path = Path.Combine(_folder, "x.foliolib");
        from.ExportPackage(path, "2.4");
        for (int i = 0; i < 2; i++) to.ImportPackage(new LibraryPackage(path), File.Delete);
        var s = to.Snapshot();
        Assert.Equal([here], s.References[paper]);
        Assert.Equal([here], s.Related[b]);
        Assert.Equal([b], s.Related[here]);
    }

    [Fact]
    public void TheGraphJoinsNotedAndFoundLinks()
    {
        using var library = Library.Temporary();
        var ids = new[] { "A", "B", "C", "D" }.Select(t => Paper(library, t)).ToList();
        library.Link(ids[0], [ids[1]], RelationKind.Reference);
        library.Link(ids[2], [ids[3]], RelationKind.Related);
        var now = DateTime.UtcNow;
        library.SaveCitationRecords([new(ids[0], "W1", ["W2", "W3", "W1"], now), new(ids[1], "W2", [], now), new(ids[2], "W3", [], now), new("gone", "W4", [], now)]);
        var graph = new PaperGraph(library.Snapshot(), library.CitationRecords());
        Assert.Equal(["A", "B", "C", "D"], graph.Nodes.Select(n => n.Title).Order());
        Assert.Equal([ids[1]], graph.Edges.Where(e => e is { Kind: "reference", Auto: false }).Select(e => e.To));
        Assert.Equal([new(ids[0], ids[2], "reference", true)], graph.Edges.Where(e => e.Auto));
        Assert.Single(graph.Edges, e => e.Kind == "related");
    }

    // MARK: OpenAlex

    sealed class Answers(Func<string, string?> answer) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct) =>
            Task.FromResult(answer(Uri.UnescapeDataString(request.RequestUri!.AbsoluteUri)) is { } json
                ? new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(json, Encoding.UTF8, "application/json") }
                : new HttpResponseMessage(HttpStatusCode.NotFound));
    }

    static MetadataEngine Engine(Func<string, string?> answer) => new(null, new Answers(answer));

    [Fact]
    public async Task ListsWhatAPaperCitesAndWhatIsRelated()
    {
        var engine = Engine(url =>
        {
            if (url.Contains("/works/doi:10.1/a"))
                return """{"id":"https://openalex.org/W1","title":"A","referenced_works":["https://openalex.org/W2","https://openalex.org/W3","https://openalex.org/W9"],"related_works":["https://openalex.org/W4","https://openalex.org/W2"]}""";
            Assert.Contains("filter=openalex:W2|W3|W4|W9", url);
            return """
                {"results":[
                 {"id":"https://openalex.org/W2","doi":"https://doi.org/10.1/b","title":"Less cited","publication_year":2015,"cited_by_count":3,"authorships":[{"author":{"display_name":"Ada Lovelace"}}],
                  "best_oa_location":{"pdf_url":"https://pub.example/b.pdf","is_oa":true},
                  "locations":[{"landing_page_url":"http://arxiv.org/abs/1505.04597v2","is_oa":true},{"pdf_url":"https://closed.example/b.pdf","is_oa":false}]},
                 {"id":"https://openalex.org/W3","title":"More cited","cited_by_count":90,"locations":[]},
                 {"id":"https://openalex.org/W4","title":"Near","cited_by_count":1}]}
                """;
        });
        var network = Assert.IsType<CitationNetworkResult.Found>(await engine.CitationNetwork(new Metadata("A") { Doi = "10.1/A" })).Network;
        Assert.Equal("W1", network.WorkId);
        Assert.Equal(["W3", "W2"], network.References.Select(w => w.Id));
        Assert.Equal(["W4"], network.Related.Select(w => w.Id));
        Assert.Equal(["https://arxiv.org/pdf/1505.04597", "https://pub.example/b.pdf"], network.References[1].Pdfs);
        Assert.Empty(network.References[0].Pdfs);
        Assert.Equal(("Lovelace", "10.1/b"), (network.References[1].Metadata.Authors[0].Family, network.References[1].Metadata.Doi));
    }

    [Fact]
    public async Task APaperWithoutIdentifiersIsFoundByItsWholeTitle()
    {
        var engine = Engine(url => url.Contains("title.search")
            ? """{"results":[{"id":"https://openalex.org/W5","title":"Deep learning for cats and dogs","publication_year":2019},{"id":"https://openalex.org/W6","title":"Deep Learning for Cats","publication_year":2020}]}""" : null);
        Assert.Equal("W6", Assert.IsType<CitationNetworkResult.Found>(await engine.CitationNetwork(new Metadata("Deep learning for cats") { Year = 2020 })).Network.WorkId);
    }

    [Fact]
    public async Task NoNetworkIsNotTheSameAsNotFound()
    {
        var paper = new Metadata("A") { Doi = "10.1/a" };
        Assert.IsType<CitationNetworkResult.NetworkError>(await Engine(_ => throw new HttpRequestException()).CitationNetwork(paper));
        Assert.IsType<CitationNetworkResult.NotFound>(await Engine(_ => null).CitationNetwork(paper));
    }

    [Fact]
    public async Task RecordsGoToThePapersTheyAreOf()
    {
        static Item Make(string id, string title, string? doi = null, string? arxiv = null) => new(ItemKind.Regular, title, null, id) { Doi = doi, ArxivId = arxiv };
        Item[] papers = [Make("a", "One", "10.1/A"), Make("b", "Segment Anything", arxiv: "2304.02643"), Make("c", "Unknown", "10.1/c"), Make("d", "No identifier")];
        var records = await Engine(_ => """
            {"results":[{"id":"https://openalex.org/W1","doi":"https://doi.org/10.1/a","title":"One","referenced_works":["https://openalex.org/W2"]},
             {"id":"https://openalex.org/W2","doi":"https://doi.org/10.1109/iccv.371","title":"Segment Anything","locations":[{"landing_page_url":"https://arxiv.org/abs/2304.02643"}],"referenced_works":[]}]}
            """).CitationRecords(papers);
        var byItem = records!.ToDictionary(r => r.ItemId);
        Assert.Equal("W1", byItem["a"].WorkId);
        Assert.Equal(["W2"], byItem["a"].Cited);
        Assert.Equal("W2", byItem["b"].WorkId);
        Assert.Equal("", byItem["c"].WorkId);
        Assert.False(byItem.ContainsKey("d"));
        Assert.Null(await Engine(_ => throw new HttpRequestException()).CitationRecords(papers));
    }
}
