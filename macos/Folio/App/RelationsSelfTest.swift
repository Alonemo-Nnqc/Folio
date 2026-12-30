#if DEBUG
import AppKit
import FolioCore

/// `-FolioRelationsSelfTest <log>`, in a throwaway demo library: PDFs added as references (REF-02), the rows under a paper
/// chosen, and links taken away with the paper kept.
enum RelationsSelfTest {
    static func run(model: AppModel, log: String) {
        Task { @MainActor in
            var lines: [String] = []
            func check(_ ok: Bool, _ what: String) { lines.append((ok ? "ok   " : "FAIL ") + what) }
            func wait(_ done: () -> Bool) async { for _ in 0..<50 where !done() { try? await Task.sleep(for: .milliseconds(100)) } }
            defer { try? lines.joined(separator: "\n").write(toFile: log, atomically: true, encoding: .utf8) }

            let papers = model.rows.compactMap { model.snapshot.items[$0] }.filter { $0.kind == .regular && model.defaultFile(of: $0.id)?.isPDF == true
                && model.snapshot.linked($0.id, as: .reference).isEmpty }
            guard papers.count >= 3, let list = model.itemListController else { return check(false, "a demo library with three papers") }
            let paper = papers[0].id, known = papers[1].id
            // One the library does not have: a page of its own.
            let folder = FileManager.default.temporaryDirectory.appending(path: "folio-relations-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let new = folder.appending(path: "New reference.pdf")
            var box = CGRect(x: 0, y: 0, width: 300, height: 300)
            let context = CGContext(new as CFURL, mediaBox: &box, nil)
            context?.beginPDFPage(nil)
            context?.fill(CGRect(x: 10, y: 10, width: Int.random(in: 20...250), height: Int.random(in: 20...250)))
            context?.endPDFPage()
            context?.closePDF()
            let files = [new] + [known, paper].compactMap { model.defaultFile(of: $0).map(model.fileURL) }
            let before = model.snapshot.items.count
            model.importer.importReferences(files, of: paper, toGroup: nil)
            await wait { model.snapshot.linked(paper, as: .reference).count == 2 }
            try? await Task.sleep(for: .milliseconds(500))
            let cited = model.snapshot.linked(paper, as: .reference)
            check(cited.count == 2 && cited.contains(known), "a new PDF and a known one are references, the paper's own PDF is not")
            check(model.snapshot.items.count == before + 1, "the known one was not imported again")
            check(model.snapshot.referencedBy[known]?.contains(paper) == true, "the known one says who cites it")

            let outline = list.outline
            @MainActor func row(_ match: @MainActor (Any?) -> Bool) -> Int? {
                for row in 0..<outline.numberOfRows where match(outline.item(atRow: row)) { return row }
                return nil
            }
            let link = PaperLink(itemId: paper, kind: .reference, relatedId: known)
            await wait { row { ($0 as? LinkNode)?.link == link } != nil }
            guard let linkRow = row({ ($0 as? LinkNode)?.link == link }), let groupRow = row({ ($0 as? LinkGroupNode)?.group == .init(itemId: paper, kind: .reference) }) else {
                return check(false, "the new references are open in the list")
            }
            check(true, "the new references are open in the list")
            outline.selectRowIndexes([groupRow], byExtendingSelection: false)
            check(model.selectedItemIDs == [paper] && model.selectedLinkGroup != nil, "the 参考文献 row stands for its paper")
            model.deleteSelection(command: true)
            try? await Task.sleep(for: .milliseconds(200))
            check(model.snapshot.items[paper]?.isTrashed == false && model.snapshot.linked(paper, as: .reference).count == 2, "deleting on it does nothing")
            outline.selectRowIndexes([linkRow], byExtendingSelection: false)
            check(model.selectedItemIDs == [known], "a reference's row shows that paper")
            list.update()
            check(outline.selectedRowIndexes == [linkRow], "the row stays the one chosen after an update")
            model.deleteSelection(command: true)
            await wait { model.snapshot.linked(paper, as: .reference).count == 1 }
            check(model.snapshot.linked(paper, as: .reference).count == 1 && model.snapshot.items[known]?.isTrashed == false, "deleting takes the link away and keeps the paper")
            check(model.selectedLinks.isEmpty && model.selectedItemIDs.isEmpty, "nothing is chosen afterwards")

            // The graph: its toolbar, its menus, and the way back.
            model.graphs.show(.library)
            await wait { model.graphs.controller?.count != nil }
            guard let graph = model.graphs.controller, let toolbar = graph.window?.toolbar else { return check(false, "the graph opens") }
            check((graph.count ?? 0) > 1 && graph.window?.subtitle.contains("\(graph.count ?? 0)") == true, "the graph opens and tells how many papers it shows")
            func has(_ id: NSToolbarItem.Identifier) -> Bool { toolbar.items.contains { $0.itemIdentifier == id } }
            check(!has(.graphLevels) && !has(.graphBack) && has(.graphSearch), "the whole library has no levels and nothing to go back to")
            model.graphs.show(.paper(paper))
            await wait { graph.count != nil }
            check(has(.graphLevels) && has(.graphBack), "around a paper there are levels and a way back")
            _ = try? await graph.webView.evaluateJavaScript("folio.next(); 1")
            for (id, titles) in [(NSToolbarItem.Identifier.graphScope, 2), (.graphShows, 2)] {
                guard let menu = (toolbar.items.first { $0.itemIdentifier == id } as? NSMenuToolbarItem)?.menu else { check(false, "a menu"); continue }
                graph.menuNeedsUpdate(menu)
                check(menu.items.count >= titles && menu.items.contains { $0.state == .on }, "the menu \(id.rawValue) has its choices, the present one ticked")
            }
            _ = try? await graph.webView.evaluateJavaScript("folio.search('a'); folio.next(); 1")
            await wait { !graph.targetItemIds.isEmpty }
            check(graph.targetItemIds.count == 1, "a paper found is chosen, and the menu bar acts on it")
            graph.goBack(nil)
            await wait { graph.count != nil }
            check(!has(.graphLevels) && !has(.graphBack), "back at the library")
            graph.window?.close()
            check(model.graphs.controller == nil, "closed, it is gone")
        }
    }
}
#endif
