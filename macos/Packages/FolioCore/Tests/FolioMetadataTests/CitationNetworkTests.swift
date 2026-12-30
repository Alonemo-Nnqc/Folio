import FolioCore
import Foundation
import Testing
@testable import FolioMetadata

@Suite struct CitationNetworkTests {
    private static func json(_ text: String) -> (Data, Int) { (Data(text.utf8), 200) }

    @Test func listsWhatAPaperCitesAndWhatIsRelated() async throws {
        let engine = MetadataEngine.testing { url in
            let address = url.absoluteString.removingPercentEncoding ?? ""
            if address.contains("/works/doi:10.1/a") {
                return Self.json(#"{"id":"https://openalex.org/W1","title":"A","referenced_works":["https://openalex.org/W2","https://openalex.org/W3","https://openalex.org/W9"],"related_works":["https://openalex.org/W4","https://openalex.org/W2"]}"#)
            }
            #expect(address.contains("filter=openalex:W2|W3|W4|W9"))
            return Self.json(#"""
            {"results":[
             {"id":"https://openalex.org/W2","doi":"https://doi.org/10.1/b","title":"Less cited","publication_year":2015,"cited_by_count":3,"authorships":[{"author":{"display_name":"Ada Lovelace"}}],
              "best_oa_location":{"pdf_url":"https://pub.example/b.pdf","is_oa":true},
              "locations":[{"landing_page_url":"http://arxiv.org/abs/1505.04597v2","is_oa":true},{"pdf_url":"https://closed.example/b.pdf","is_oa":false}]},
             {"id":"https://openalex.org/W3","title":"More cited","cited_by_count":90,"locations":[]},
             {"id":"https://openalex.org/W4","title":"Near","cited_by_count":1}]}
            """#)
        }
        var paper = Metadata(title: "A")
        paper.doi = "10.1/A"
        guard case .found(let network) = await engine.citationNetwork(of: paper) else { Issue.record("not found"); return }
        #expect(network.workId == "W1")
        #expect(network.references.map(\.id) == ["W3", "W2"], "most cited first; W9 is unknown to OpenAlex")
        #expect(network.related.map(\.id) == ["W4"], "what it cites is not listed twice")
        #expect(network.references[1].pdfs.map(\.absoluteString) == ["https://arxiv.org/pdf/1505.04597", "https://pub.example/b.pdf"])
        #expect(network.references[0].pdfs.isEmpty)
        #expect(network.references[1].metadata.authors.first?.family == "Lovelace" && network.references[1].metadata.doi == "10.1/b")
    }

    @Test func aPaperWithoutIdentifiersIsFoundByItsWholeTitle() async throws {
        let engine = MetadataEngine.testing { url in
            #expect(url.absoluteString.contains("title.search"))
            return Self.json(#"{"results":[{"id":"https://openalex.org/W5","title":"Deep learning for cats and dogs","publication_year":2019},{"id":"https://openalex.org/W6","title":"Deep Learning for Cats","publication_year":2020}]}"#)
        }
        var paper = Metadata(title: "Deep learning for cats")
        paper.year = 2020
        guard case .found(let network) = await engine.citationNetwork(of: paper) else { Issue.record("not found"); return }
        #expect(network.workId == "W6")
    }

    @Test func noNetworkIsNotTheSameAsNotFound() async throws {
        var paper = Metadata(title: "A")
        paper.doi = "10.1/a"
        #expect(await MetadataEngine.testing { _ in throw URLError(.notConnectedToInternet) }.citationNetwork(of: paper) == .networkError)
        #expect(await MetadataEngine.testing { _ in (Data(), 404) }.citationNetwork(of: paper) == .notFound)
    }

    @Test func recordsGoToThePapersTheyAreOf() async throws {
        func item(_ id: String, doi: String? = nil, arxiv: String? = nil, _ title: String) -> Item {
            var item = Item(id: id, kind: .regular, title: title)
            item.doi = doi
            item.arxivId = arxiv
            return item
        }
        let papers = [item("a", doi: "10.1/A", "One"), item("b", arxiv: "2304.02643", "Segment Anything"), item("c", doi: "10.1/c", "Unknown"), item("d", "No identifier")]
        let engine = MetadataEngine.testing { _ in
            Self.json(#"""
            {"results":[{"id":"https://openalex.org/W1","doi":"https://doi.org/10.1/a","title":"One","referenced_works":["https://openalex.org/W2"]},
             {"id":"https://openalex.org/W2","doi":"https://doi.org/10.1109/iccv.371","title":"Segment Anything","locations":[{"landing_page_url":"https://arxiv.org/abs/2304.02643"}],"referenced_works":[]}]}
            """#)
        }
        let records = try #require(await engine.citationRecords(for: papers))
        let byItem = Dictionary(uniqueKeysWithValues: records.map { ($0.itemId, $0) })
        #expect(byItem["a"]?.workId == "W1" && byItem["a"]?.citedIds == ["W2"])
        #expect(byItem["b"]?.workId == "W2", "the preprint is filed under the published paper")
        #expect(byItem["c"]?.workId == "", "asked for, and not there")
        #expect(byItem["d"] == nil)
        #expect(await MetadataEngine.testing { _ in throw URLError(.timedOut) }.citationRecords(for: papers) == nil)
    }
}
