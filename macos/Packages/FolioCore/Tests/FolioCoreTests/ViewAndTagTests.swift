import Foundation
import GRDB
import PDFKit
import Testing
@testable import FolioCore

@Suite struct TagTests {
    @Test func tagNamesAreValidatedAndUnique() throws {
        let lib = try Library.temporary()
        #expect(throws: LibraryError.emptyName) { try lib.createTag(name: " ", colorHex: "#FF0000") }
        let tag = try lib.createTag(name: "Mamba", colorHex: "#FF0000")
        #expect(throws: LibraryError.duplicateTagName("MAMBA")) { try lib.createTag(name: "MAMBA", colorHex: "#00FF00") }
        try lib.updateTag(tag.id, name: "Mamba 模型", colorHex: "#007AFF")
        #expect(try lib.snapshot().tagsById[tag.id]?.colorHex == "#007AFF")
    }

    @Test func tagsApplyInBatchAndDeleteEverywhere() throws {
        let lib = try Library.temporary()
        let a = try lib.importItem("A")
        let b = try lib.importItem("B")
        let tag = try lib.createTag(name: "必读", colorHex: "#FF3B30")
        try lib.setTag(tag.id, onItems: [a, b], enabled: true)
        #expect(Set(try lib.rows(.tag(tag.id))) == [a, b])
        #expect(try lib.itemCount(withTag: tag.id) == 2)
        try lib.setTag(tag.id, onItems: [b], enabled: false)
        #expect(try lib.rows(.tag(tag.id)) == [a])
        try lib.deleteTag(tag.id)
        #expect(try lib.snapshot().itemTags[a] == nil)
    }
}

@Suite struct ViewResolverTests {
    @Test func builtInViews() throws {
        let lib = try Library.temporary()
        let g = try lib.createGroup(name: "G")
        let filed = try lib.importItem("Filed", toGroup: g.id)
        let loose = try lib.importOne(try Fixture.pdf(lines: ["loose file"]))
        let gone = try lib.importItem("Gone")
        try lib.trashItems([gone])
        #expect(Set(try lib.rows(.all)) == [filed, loose])
        #expect(try lib.rows(.unfiled) == [loose])
        #expect(try lib.rows(.trash) == [gone])
    }

    @Test func statusScopesHoldWhatIsReadAndNothingElse() throws {
        let lib = try Library.temporary()
        let a = try lib.importItem("A"), b = try lib.importItem("B"), c = try lib.importItem("C"), gone = try lib.importItem("Gone")
        try lib.updateItem(a) { $0.readStatus = .reading }
        try lib.updateItem(b) { $0.readStatus = .reading }
        try lib.updateItem(c) { $0.readStatus = .read }
        try lib.updateItem(gone) { $0.readStatus = .reading }
        try lib.trashItems([gone])
        // A Markdown document is not something to read through; a PDF without metadata is.
        _ = try lib.createMarkdownDocument(title: "Notes", inGroup: nil)
        let snapshot = try lib.snapshot()
        let counts = SidebarCounts.compute(snapshot, includeSubgroupItems: true)
        #expect(counts[.status(.reading)] == 2 && counts[.status(.read)] == 1 && counts[.status(.unread)] == 0)
        // The paper read last comes first, until the order is given by hand.
        var query = ViewQuery(scope: .status(.reading))
        query.lastRead = [a: Date(timeIntervalSince1970: 4e9), b: Date(timeIntervalSince1970: 3e9)]
        #expect(ViewResolver.rows(query, in: snapshot) == [a, b])
        query.lastRead = [a: Date(timeIntervalSince1970: 3e9), b: Date(timeIntervalSince1970: 4e9)]
        #expect(ViewResolver.rows(query, in: snapshot) == [b, a])
        try lib.moveItems([a], inScope: .status(.reading), displayedOrder: [b, a], toIndex: 0)
        #expect(ViewResolver.rows(query, in: try lib.snapshot()) == [a, b])
    }

    @Test func recentHasWhatWasReadNewestFirst() throws {
        let lib = try Library.temporary()
        let a = try lib.importItem("A"), b = try lib.importItem("B"), c = try lib.importItem("C"), gone = try lib.importItem("D")
        try lib.trashItems([gone])
        let snapshot = try lib.snapshot()
        var query = ViewQuery(scope: .recent)
        #expect(ViewResolver.rows(query, in: snapshot).isEmpty)
        query.lastRead = [a: Date(timeIntervalSince1970: 1e9), b: Date(timeIntervalSince1970: 2e9), gone: Date(timeIntervalSince1970: 3e9), "deleted": Date()]
        #expect(ViewResolver.rows(query, in: snapshot) == [b, a])
        #expect(SidebarCounts.compute(snapshot, includeSubgroupItems: true, lastRead: query.lastRead)[.recent] == 2)
        query.lastRead[c] = Date(timeIntervalSince1970: 4e9)
        query.lastRead[a] = Date(timeIntervalSince1970: 5e9)
        #expect(ViewResolver.rows(query, in: snapshot) == [a, c, b])
    }

    @Test func parentGroupIncludesSubgroupItemsWhenEnabled() throws {
        let lib = try Library.temporary()
        let parent = try lib.createGroup(name: "P")
        let child = try lib.createGroup(name: "C", parentId: parent.id)
        let own = try lib.importItem("Own", toGroup: parent.id)
        let nested = try lib.importItem("Nested", toGroup: child.id)
        #expect(Set(try lib.rows(.group(parent.id))) == [own, nested])
        #expect(try lib.rows(.group(parent.id), includeSubgroups: false) == [own])
        let counts = SidebarCounts.compute(try lib.snapshot(), includeSubgroupItems: true)
        #expect(counts[.group(parent.id)] == 2)
        #expect(counts[.all] == 2)
    }

    @Test func parentGroupIncludesItemsFromEveryLevelOnce() throws {
        let lib = try Library.temporary()
        let l1 = try lib.createGroup(name: "L1")
        let l2 = try lib.createGroup(name: "L2", parentId: l1.id)
        let l3 = try lib.createGroup(name: "L3", parentId: l2.id)
        let l4 = try lib.createGroup(name: "L4", parentId: l3.id)
        let deep = try lib.importItem("Deep", toGroup: l4.id)
        let mid = try lib.importItem("Mid", toGroup: l3.id)
        _ = try lib.addItems([deep], toGroup: l2.id, includeSubgroups: false)
        #expect(Set(try lib.rows(.group(l1.id))) == [deep, mid])
        #expect(try lib.rows(.group(l1.id)).count == 2, "no duplicates")
        #expect(try lib.rows(.group(l2.id), includeSubgroups: false) == [deep])
        let counts = SidebarCounts.compute(try lib.snapshot(), includeSubgroupItems: true)
        #expect(counts[.group(l1.id)] == 2)
        #expect(counts[.group(l3.id)] == 2)
        #expect(counts[.group(l4.id)] == 1)
    }

    @Test func searchRequiresAllTokensAndMatchesTagsAndFiles() throws {
        let lib = try Library.temporary()
        let unet = try lib.importItem("UNet++ nested architecture")
        _ = try lib.importItem("Night-time scene parsing")
        let tag = try lib.createTag(name: "segmentation", colorHex: "#34C759")
        try lib.setTag(tag.id, onItems: [unet], enabled: true)
        #expect(try lib.rows(.all, search: "unet nested") == [unet])
        #expect(try lib.rows(.all, search: "unet night").isEmpty)
        #expect(try lib.rows(.all, search: "SEGMENTATION") == [unet])
        #expect(try lib.rows(.all, search: "zhang_2026_unet") == [unet], "matches the stored file name")
    }

    @Test func wholeLibrarySearchIgnoresCurrentGroupAndFulltextUnions() throws {
        let lib = try Library.temporary()
        let g = try lib.createGroup(name: "G")
        let inGroup = try lib.importItem("Alpha", toGroup: g.id)
        let outside = try lib.importItem("Alpha beta")
        let s = try lib.snapshot()
        var q = ViewQuery(scope: .group(g.id), searchText: "alpha")
        #expect(ViewResolver.rows(q, in: s) == [inGroup])
        q.searchWholeLibrary = true
        #expect(Set(ViewResolver.rows(q, in: s)) == [inGroup, outside])
        q = ViewQuery(scope: .all, searchText: "transformer", fulltextItemIds: [outside])
        #expect(ViewResolver.rows(q, in: s) == [outside])
    }

    @Test func columnSortPutsEmptyValuesLast() throws {
        let lib = try Library.temporary()
        let old = try lib.importItem("Old")
        let new = try lib.importItem("New")
        let none = try lib.importItem("None")
        try lib.updateItem(old) { $0.year = 2001 }
        try lib.updateItem(new) { $0.year = 2024 }
        try lib.updateItem(none) { $0.year = nil }
        let s = try lib.snapshot()
        let desc = ViewQuery(scope: .all, sort: SortState(column: .year, ascending: false))
        #expect(ViewResolver.rows(desc, in: s) == [new, old, none])
        let asc = ViewQuery(scope: .all, sort: SortState(column: .year, ascending: true))
        #expect(ViewResolver.rows(asc, in: s) == [old, new, none])
    }

    @Test func customOrderPersistsAndNewItemsComeFirst() throws {
        let lib = try Library.temporary()
        let a = try lib.importItem("A")
        let b = try lib.importItem("B")
        let c = try lib.importItem("C")
        let shown = try lib.rows(.all)
        #expect(shown == [c, b, a], "newest first by default")
        try lib.moveItems([a], inScope: .all, displayedOrder: shown, toIndex: 0)
        #expect(try lib.rows(.all) == [a, c, b])
        let d = try lib.importItem("D")
        #expect(try lib.rows(.all) == [d, a, c, b])
    }

    @Test func movingWhileColumnSortedSwitchesToCustomOrder() throws {
        let lib = try Library.temporary()
        let a = try lib.importItem("A")
        let b = try lib.importItem("B")
        try lib.setSort(SortState(column: .title, ascending: true), forScope: .all)
        let shown = try lib.rows(.all)
        #expect(shown == [a, b])
        try lib.moveItems([b], inScope: .all, displayedOrder: shown, toIndex: 0)
        #expect(try lib.snapshot().sort(for: .all) == .manual)
        #expect(try lib.rows(.all) == [b, a])
    }

    @Test func resolvesFiveThousandItemsQuickly() throws {
        var s = LibrarySnapshot()
        for i in 0..<5_000 {
            var item = Item(kind: .regular, title: "Paper number \(i) about segmentation")
            item.year = 2000 + i % 25
            s.items[item.id] = item
            s.searchText[item.id] = item.title.lowercased()
        }
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            _ = ViewResolver.rows(ViewQuery(scope: .all, searchText: "segmentation 12"), in: s)
            _ = ViewResolver.rows(ViewQuery(scope: .all, sort: SortState(column: .year, ascending: false)), in: s)
        }
        // Debug build budget (release target is 100 ms); shared CI runners are several times slower.
        let budget: Duration = ProcessInfo.processInfo.environment["CI"] == nil ? .milliseconds(500) : .seconds(2)
        #expect(elapsed < budget)
    }
}

@Suite struct PDFAndFulltextTests {
    @Test func extractsTextAndIndexesIt() throws {
        let lib = try Library.temporary()
        let id = try lib.importOne(try Fixture.pdf(lines: ["Vision Mamba", "state space models for dense prediction"]))
        let file = try #require(try lib.filesNeedingFulltext().first)
        let text = try #require(PDFTextExtractor.fullText(of: lib.fileURL(for: file)))
        #expect(text.contains("state space"))
        try lib.setFulltext(fileId: file.id, text: text)
        #expect(try lib.fulltextItemIds(matching: "dense predict") == [id])
        #expect(try lib.fulltextItemIds(matching: "dense banana").isEmpty)
        #expect(try lib.filesNeedingFulltext().isEmpty)
    }

    /// Chinese is found by any of its words, wherever they stand in a sentence or break at a line's end.
    @Test func findsChineseInTheText() throws {
        let lib = try Library.temporary()
        let id = try lib.importOne(try Fixture.pdf(lines: ["one"]))
        let file = try #require(try lib.filesNeedingFulltext().first)
        try lib.setFulltext([(file.id, "本文提出一种基于U-Net的医学图像分\n割方法，在三个公开数据集上取得了更好的结果。⼤量实验 (2024) 说明")])
        for query in ["图像分割", "图像", "分割方法", "U-Net", "基于u-net", "医学 数据集", "大量实验", "图像 ，", "2024"] {
            #expect(try lib.fulltextItemIds(matching: query) == [id], "\(query)")
        }
        for query in ["像图", "图像方法", "语音", "，", "图像 语音"] { #expect(try lib.fulltextItemIds(matching: query).isEmpty, "\(query)") }
        let hit = try #require(try lib.fulltextHits(matching: "图像").first)
        #expect(hit.snippet == "本文提出一种基于 U-Net 的医学«图像»分割方法，在三个公开数据集上取得了更好的结果。大量实验 (2024) 说明")
        #expect(FulltextTerms.indexed(FulltextTerms.indexed("图像U-Net")) == "图 像 U-Net" && FulltextTerms.indexed("plain words") == "plain words")
    }

    /// A library of an earlier version: PDFs with Chinese are read again, documents are put right at once.
    @Test func anEarlierIndexOfChineseIsMadeAgain() throws {
        let queue = try DatabaseQueue()
        var migrator = DatabaseMigrator()
        Migrations.register(in: &migrator)
        try migrator.migrate(queue, upTo: "v1.7-chat-agents")
        try queue.write { db in
            for (id, path, text) in [("a", "Files/a.pdf", "医学图像分割"), ("b", "Files/b.pdf", "image segmentation"), ("c", "Files/c.md", "笔记里的图像")] {
                try db.execute(sql: "INSERT INTO item (id, kind, type, title, dateAdded, dateModified) VALUES (?, 0, 'journalArticle', ?, 0, 0)", arguments: [id, id])
                try db.execute(sql: """
                    INSERT INTO file (id, itemId, relativePath, originalName, size, sha256, originalSha256, modifiedAt, dateAdded, fulltextState)
                    VALUES (?, ?, ?, ?, 1, ?, ?, 0, 0, 1)
                    """, arguments: [id, id, path, path, id, id])
                try db.execute(sql: "INSERT INTO fulltext (fileId, content) VALUES (?, ?)", arguments: [id, text])
            }
        }
        try migrator.migrate(queue)
        let pending = try queue.read { try String.fetchAll($0, sql: "SELECT id FROM file WHERE fulltextState = 0") }
        let found = try queue.read { try String.fetchAll($0, sql: "SELECT fileId FROM fulltext WHERE fulltext MATCH '\"图 像\"*'") }
        #expect(pending == ["a"] && found == ["c"])
    }

    @Test func readsHighlightAnnotations() throws {
        let url = try Fixture.pdf(lines: ["Highlighted Title", "some body text here"])
        let document = try #require(PDFDocument(url: url))
        let page = try #require(document.page(at: 0))
        let selection = try #require(page.selection(for: CGRect(x: 50, y: 730, width: 400, height: 30)))
        let bounds = selection.bounds(for: page)
        let highlight = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
        highlight.color = .yellow
        highlight.contents = "important"
        page.addAnnotation(highlight)
        #expect(document.write(to: url))

        let annotations = AnnotationReader.annotations(in: url)
        #expect(annotations.count == 1)
        #expect(annotations.first?.kind == .highlight)
        #expect(annotations.first?.comment == "important")
        #expect(annotations.first?.quotedText.contains("Highlighted") == true)
        #expect(annotations.first?.page == 1)
    }

    @Test func detectsFilesChangedOnDisk() throws {
        let lib = try Library.temporary()
        let id = try lib.importOne(try Fixture.pdf(lines: ["Original"]))
        var file = try #require(try lib.files(ofItem: id).first)
        try lib.setFulltext(fileId: file.id, text: "Original")
        #expect(try lib.refreshFingerprints().isEmpty)
        try Data("changed contents".utf8).write(to: lib.fileURL(for: file))
        #expect(try lib.refreshFingerprints() == [file.id])
        file = try #require(try lib.files(ofItem: id).first)
        #expect(file.fulltextState == .pending)
        #expect(file.sha256 != file.originalSha256)
    }
}

@Suite struct BulkImportTests {
    @Test func importsGroupsTagsItemsAndSkipsDuplicates() throws {
        let lib = try Library.temporary()
        let dir = try Fixture.directory()
        let pdf = try Fixture.pdf(named: "z.pdf", lines: ["Zotero paper"], in: dir)
        var meta = Fixture.metadata("Zotero Paper", doi: "10.9/z")
        meta.type = .conferencePaper
        let prepared = PreparedLibrary(
            groups: [PreparedGroup(key: "P", name: "Parent", position: 0),
                     PreparedGroup(key: "C", name: "Child", parentKey: "P", position: 0)],
            tags: [PreparedTag(name: "Colored", colorHex: "#FF2D55")],
            entries: [
                PreparedEntry(kind: .regular(meta), files: [PreparedFile(sourceURL: pdf, originalName: "z.pdf", dateAdded: Date())],
                              groupKeys: ["C"], tagNames: ["Colored", "plain"], dateAdded: Date(timeIntervalSince1970: 1_000),
                              dateModified: Date(timeIntervalSince1970: 2_000)),
                PreparedEntry(kind: .regular(meta), files: [], dateAdded: Date(), dateModified: Date()),
                PreparedEntry(kind: .regular(Fixture.metadata("No file")),
                              files: [PreparedFile(sourceURL: dir.appending(path: "missing.pdf"), originalName: "m.pdf", dateAdded: Date())],
                              dateAdded: Date(), dateModified: Date()),
            ])
        let summary = try lib.importPrepared(prepared)
        #expect(summary.itemsImported == 2)
        #expect(summary.duplicatesSkipped == 1)
        #expect(summary.missingFiles == 1)
        #expect(summary.groupsCreated == 2)
        #expect(summary.tagsCreated == 2)

        let s = try lib.snapshot()
        let child = try #require(s.groupsById.values.first { $0.name == "Child" })
        #expect(s.groupsById[child.parentId ?? ""]?.name == "Parent")
        let item = try #require(s.items.values.first { $0.title == "Zotero Paper" })
        #expect(item.dateAdded == Date(timeIntervalSince1970: 1_000))
        #expect(s.itemGroups[item.id] == [child.id])
        #expect(Set(s.tags(of: item.id).map(\.name)) == ["Colored", "plain"])
        #expect(s.tags.first { $0.name == "plain" }?.colorHex == "#8E8E93")
        #expect(s.files(of: item.id).first?.relativePath == "Files/Zhang_2026_Zotero Paper.pdf")

        let again = try lib.importPrepared(prepared)
        #expect(again.itemsImported == 0)
        #expect(again.groupsCreated == 0)
        #expect(again.tagsCreated == 0)
    }

    @Test func importsNestedGroupsParentsFirstUpToFourLevels() throws {
        let lib = try Library.temporary()
        // Children listed before their parents, with positions that would put them first.
        let groups = [
            PreparedGroup(key: "5", name: "Five", parentKey: "4", position: 0),
            PreparedGroup(key: "4", name: "Four", parentKey: "3", position: 0),
            PreparedGroup(key: "3", name: "Three", parentKey: "2", position: 0),
            PreparedGroup(key: "2", name: "Two", parentKey: "1", position: 0),
            PreparedGroup(key: "1", name: "One", position: 9),
        ]
        let summary = try lib.importPrepared(PreparedLibrary(groups: groups))
        #expect(summary.groupsCreated == 4, "the fifth level is skipped")
        let s = try lib.snapshot()
        let four = try #require(s.groupsById.values.first { $0.name == "Four" })
        #expect(s.groupPath(four.id) == ["One", "Two", "Three", "Four"])
    }

    @Test func namesImportedTranslationsByWhoMadeThemNotByNumber() throws {
        let lib = try Library.temporary()
        let dir = try Fixture.directory()
        let original = try Fixture.pdf(named: "w.pdf", lines: ["Original"], in: dir)
        let gemini = try Fixture.pdf(named: "w.compare.pdf", lines: ["Gemini"], in: dir)
        let google = try Fixture.pdf(named: "w2.compare.pdf", lines: ["Google"], in: dir)
        let entry = PreparedEntry(kind: .regular(Fixture.metadata("Night Parsing")), files: [
            PreparedFile(sourceURL: original, originalName: "w.pdf", dateAdded: Date()),
            PreparedFile(sourceURL: gemini, originalName: "w.compare.pdf", dateAdded: Date(), translationKind: .dual, translatedBy: "Gemini"),
            PreparedFile(sourceURL: google, originalName: "w.compare.pdf", dateAdded: Date(), translationKind: .dual, translatedBy: "Google"),
        ], dateAdded: Date(), dateModified: Date())
        try lib.importPrepared(PreparedLibrary(entries: [entry]))

        let s = try lib.snapshot()
        let item = try #require(s.items.values.first)
        let files = s.files(of: item.id).sorted { $0.relativePath < $1.relativePath }
        #expect(files.map(\.fileName) == ["Zhang_2026_Night Parsing (bilingual · Gemini).pdf", "Zhang_2026_Night Parsing (bilingual · Google).pdf",
                                          "Zhang_2026_Night Parsing.pdf"])
        let source = try #require(files.last)
        #expect(item.defaultFileId == source.id)
        #expect(files.dropLast().allSatisfy { $0.translationOf == source.id && $0.translationKind == .dual })
        #expect(files.map { FileLabel.title(of: $0, among: files, defaultFileId: item.defaultFileId) }
                == ["Bilingual · Gemini", "Bilingual · Google", "Original"])

        #expect(try lib.importPrepared(PreparedLibrary(entries: [entry])).translationsRecognized == 0, "nothing left to repair")

        // New metadata renames the files; the translations keep their notes instead of becoming "… 2".
        try lib.updateMetadata(item.id, Fixture.metadata("Night Parsing Revisited"), autoRename: true)
        #expect(Set(try lib.files(ofItem: item.id).map(\.fileName)) == [
            "Zhang_2026_Night Parsing Revisited.pdf", "Zhang_2026_Night Parsing Revisited (bilingual · Gemini).pdf",
            "Zhang_2026_Night Parsing Revisited (bilingual · Google).pdf"])
    }

    @Test func importingAgainRepairsTranslationsImportedAsPlainFiles() throws {
        let lib = try Library.temporary()
        let dir = try Fixture.directory()
        let original = try Fixture.pdf(named: "w.pdf", lines: ["Original"], in: dir)
        let google = try Fixture.pdf(named: "w.compare.pdf", lines: ["Google"], in: dir)
        func entry(knowing: Bool) -> PreparedEntry {
            PreparedEntry(kind: .regular(Fixture.metadata("Night Parsing")), files: [
                PreparedFile(sourceURL: original, originalName: "w.pdf", dateAdded: Date()),
                PreparedFile(sourceURL: google, originalName: "w.compare.pdf", dateAdded: Date(),
                             translationKind: knowing ? .dual : nil, translatedBy: knowing ? "Google" : nil),
            ], dateAdded: Date(), dateModified: Date())
        }
        // As Folio 1.0.0 imported it: a second plain file, "… 2.pdf".
        try lib.importPrepared(PreparedLibrary(entries: [entry(knowing: false)]))
        let item = try #require(try lib.snapshot().items.values.first)
        #expect(Set(try lib.files(ofItem: item.id).map(\.fileName)) == ["Zhang_2026_Night Parsing.pdf", "Zhang_2026_Night Parsing 2.pdf"])

        let summary = try lib.importPrepared(PreparedLibrary(entries: [entry(knowing: true)]))
        #expect(summary.itemsImported == 0 && summary.translationsRecognized == 1)
        let files = try lib.files(ofItem: item.id)
        let source = try #require(files.first { $0.translationKind == nil })
        let translation = try #require(files.first { $0.translationKind == .dual })
        #expect(translation.fileName == "Zhang_2026_Night Parsing (bilingual · Google).pdf")
        #expect(translation.translatedBy == "Google" && translation.translationOf == source.id)
        #expect(FileManager.default.fileExists(atPath: lib.fileURL(for: translation).path))
    }
}
