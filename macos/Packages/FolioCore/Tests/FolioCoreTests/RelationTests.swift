import Foundation
import Testing
@testable import FolioCore

@Suite struct RelationTests {
    @Test func referencesAreListedUnderThePaperAndKnowWhoCitesThem() throws {
        let library = try Library.temporary()
        let paper = try library.importItem("Paper"), a = try library.importItem("A"), b = try library.importItem("B")
        #expect(try library.link(paper, to: [a, b, paper], as: .reference) == [a, b], "a paper does not cite itself")
        #expect(try library.link(paper, to: [a], as: .reference).isEmpty)
        #expect(try library.link(a, to: [b], as: .related) == [b])
        #expect(try library.link(b, to: [a], as: .related).isEmpty, "related holds both ways")
        var s = try library.snapshot()
        #expect(s.references[paper] == [a, b] && s.referencedBy[a] == [paper] && s.references[a] == nil)
        #expect(s.related[a] == [b] && s.related[b] == [a])

        try library.unlink(b, from: [a], as: .related)
        try library.unlink(paper, from: [b], as: .reference)
        s = try library.snapshot()
        #expect(s.related.isEmpty && s.references[paper] == [a] && s.items[b] != nil)
    }

    @Test func thetrashHidesALinkAndRestoringBringsItBack() throws {
        let library = try Library.temporary()
        let paper = try library.importItem("Paper"), a = try library.importItem("A")
        try library.link(paper, to: [a], as: .reference)
        try library.trashItems([a])
        #expect(try library.snapshot().references.isEmpty)
        try library.restoreItems([a])
        #expect(try library.snapshot().references[paper] == [a])
        try library.purgeItems([a])
        #expect(try library.snapshot().references.isEmpty)
    }

    /// A reference's PDF imported, then found to be a paper the library has: that paper is the reference, whatever is done with the PDF.
    @Test(arguments: [true, false]) func aReferenceFoundToBeAKnownPaperIsThatPaper(keepFile: Bool) throws {
        let library = try Library.temporary()
        let paper = try library.importItem("Paper"), known = try library.importItem("Known", doi: "10.1/k")
        let loose = try library.importOne(Fixture.pdf(named: "loose.pdf", lines: ["Known", "another copy"]))
        try library.link(paper, to: [loose], as: .reference)
        if keepFile { try library.mergeStandalone(loose, intoItem: known, autoRename: false) } else { try library.discardStandalone(loose, inFavourOf: known) }
        let s = try library.snapshot()
        #expect(s.references[paper] == [known] && s.items[loose] == nil)
    }

    @Test func aPaperAddedAsItsOwnReferenceDoesNotCiteItself() throws {
        let library = try Library.temporary()
        let paper = try library.importItem("Paper")
        let loose = try library.importOne(Fixture.pdf(named: "loose.pdf", lines: ["Paper", "copy"]))
        try library.link(paper, to: [loose], as: .reference)
        try library.discardStandalone(loose, inFavourOf: paper)
        #expect(try library.snapshot().references.isEmpty)
    }

    @Test func manyReferencesShareASubgroup() throws {
        let library = try Library.temporary()
        #expect(try library.groupForReferences(named: "参考文献", in: nil) == nil)
        var parent = try library.createGroup(name: "课题")
        let made = try library.groupForReferences(named: "参考文献", in: parent.id)
        #expect(try library.groupForReferences(named: "参考文献", in: parent.id) == made && made != parent.id)
        #expect(try library.groupForReferences(named: "参考文献", in: made) == made)
        while try library.snapshot().groupDepth(parent.id) < LibraryGroup.maximumDepth { parent = try library.createGroup(name: "下级", parentId: parent.id) }
        #expect(try library.groupForReferences(named: "参考文献", in: parent.id) == parent.id, "no deeper than groups nest")
    }

    @Test func linksTravelInAPackage() throws {
        let from = try Library.temporary(), to = try Library.temporary()
        let paper = try from.importItem("Paper"), a = try from.importItem("A", doi: "10.1/a"), b = try from.importItem("B")
        let here = try to.importItem("A", doi: "10.1/a")
        try from.link(paper, to: [a], as: .reference)
        try from.link(b, to: [a], as: .related)
        let url = try Fixture.directory().appending(path: "x.foliolib")
        _ = try from.exportPackage(to: url, appVersion: "2.4")
        for _ in 0..<2 { _ = try to.importPackage(LibraryPackage(url: url), discard: { try FileManager.default.removeItem(at: $0) }) }
        let s = try to.snapshot()
        #expect(s.references[paper] == [here] && s.related[b] == [here] && s.related[here] == [b])
    }

    @Test func theGraphJoinsNotedAndFoundLinks() throws {
        let library = try Library.temporary()
        let ids = try ["A", "B", "C", "D"].map { try library.importItem($0) }
        try library.link(ids[0], to: [ids[1]], as: .reference)
        try library.link(ids[2], to: [ids[3]], as: .related)
        try library.saveCitationRecords([CitationRecord(itemId: ids[0], workId: "W1", cited: ["W2", "W3", "W1"]), CitationRecord(itemId: ids[1], workId: "W2", cited: []),
                                         CitationRecord(itemId: ids[2], workId: "W3", cited: []), CitationRecord(itemId: "gone", workId: "W4", cited: [])])
        let graph = PaperGraph(try library.snapshot(), records: try library.citationRecords())
        #expect(graph.nodes.map(\.title) == ["A", "B", "C", "D"])
        #expect(graph.edges.filter { $0.kind == .reference && !$0.auto }.map(\.to) == [ids[1]])
        #expect(graph.edges.filter(\.auto) == [.init(from: ids[0], to: ids[2], kind: .reference, auto: true)], "one line for what is noted already")
        #expect(graph.edges.filter { $0.kind == .related }.count == 1)
    }
}
