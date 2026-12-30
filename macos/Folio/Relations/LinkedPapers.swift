import AppKit
import FolioCore
import FolioMetadata
import UniformTypeIdentifiers

/// One paper listed under another's 参考文献 or 相关论文 (REF-03).
struct PaperLink: Hashable {
    /// All of one kind under one paper: the row they are listed under.
    struct Group: Hashable {
        var itemId: String
        var kind: RelationKind
    }

    var itemId: String
    var kind: RelationKind
    var relatedId: String
}

extension RelationKind {
    var title: String {
        switch self {
        case .reference: String(localized: "参考文献")
        case .related: String(localized: "相关论文")
        }
    }

    var symbol: String {
        switch self {
        case .reference: "text.book.closed"
        case .related: "link"
        }
    }
}

/// Saves works found online into the library as papers linked to another, and fetches their free PDFs (REF-07/08).
final class LinkedPapers {
    private weak var model: AppModel?
    /// What the lists shown last hold, by OpenAlex id: the browser extension sends back ids.
    private var works: [String: LinkedWork] = [:]
    /// Publishers and arXiv are asked for a few at a time.
    private static let downloads = 3

    init(model: AppModel) { self.model = model }

    func network(of metadata: Metadata) async -> CitationNetworkResult {
        guard let resolver = model?.importer.resolver else { return .notFound }
        let result = await Task.detached(priority: .userInitiated) { await resolver.citationNetwork(of: metadata) }.value
        if case .found(let network) = result {
            if works.count > 5000 { works = [:] }
            for work in network.references + network.related { works[work.id] = work }
        }
        return result
    }

    /// The works with these ids, asked for again where the list is no longer known (Folio was restarted).
    func works(ids: [String]) async -> [LinkedWork]? {
        let missing = ids.filter { works[$0] == nil }
        if !missing.isEmpty, let resolver = model?.importer.resolver {
            guard let found = await Task.detached(operation: { await resolver.linkedWorks(ids: missing) }).value else { return nil }
            for work in found { works[work.id] = work }
        }
        return ids.compactMap { works[$0] }
    }

    /// The papers the library has already among `list`, by work id.
    func known(_ list: [LinkedWork]) async -> [String: String] {
        guard let library = model?.library else { return [:] }
        return await Task.detached(priority: .userInitiated) {
            var known: [String: String] = [:]
            for work in list { known[work.id] = try? library.existingItem(for: work.metadata) }
            return known
        }.value
    }

    struct Saved { var created = 0, known = 0, downloading = 0 }

    /// Papers for the works, in the 参考文献 subgroup of `groupId`, linked to `itemId`. Their PDFs follow in the background.
    func save(references: [LinkedWork], related: [LinkedWork], for itemId: String, inGroup groupId: String?) async throws -> Saved {
        guard let model else { return Saved() }
        let library = model.library, name = RelationKind.reference.title
        let (saved, wanted) = try await Task.detached(priority: .userInitiated) {
            var saved = Saved(), wanted: [(id: String, pdfs: [URL])] = []
            let group = try library.groupForReferences(named: name, in: groupId)
            for (list, kind) in [(references, RelationKind.reference), (related, .related)] {
                var ids: [String] = []
                for work in list {
                    let id: String
                    switch try library.createItem(work.metadata, inGroup: group) {
                    case .created(let new):
                        id = new
                        saved.created += 1
                    case .duplicate(let existing):
                        id = existing
                        saved.known += 1
                    }
                    ids.append(id)
                    if !work.pdfs.isEmpty, id != itemId, !wanted.contains(where: { $0.id == id }), try !library.files(ofItem: id).contains(where: \.isPDF) {
                        wanted.append((id, work.pdfs))
                    }
                }
                try library.link(itemId, to: ids, as: kind)
            }
            saved.downloading = wanted.count
            return (saved, wanted)
        }.value
        let kind: RelationKind = references.isEmpty ? .related : .reference
        model.expandRequest = .init(itemId: itemId, kind: kind)
        var parts = [String(localized: "已添加 \(saved.created) 篇论文")]
        if saved.known > 0 { parts.append(String(localized: "\(saved.known) 篇已在文献库，已关联")) }
        if !wanted.isEmpty { parts.append(String(localized: "正在下载 \(wanted.count) 篇 PDF…")) }
        model.toasts.show(parts.joined(separator: String(localized: "，")), systemImage: kind.symbol)
        if !wanted.isEmpty { Task { await download(wanted, into: library) } }
        return saved
    }

    private func download(_ wanted: [(id: String, pdfs: [URL])], into library: Library) async {
        guard let model else { return }
        let mailto = model.settings.crossrefMailto, rename = model.settings.autoRenameFiles
        var attached = 0
        await withTaskGroup(of: String?.self) { group in
            var next = wanted.makeIterator()
            func start() {
                guard let paper = next.next() else { return }
                group.addTask { await Self.fetch(paper.pdfs, for: paper.id, into: library, mailto: mailto, rename: rename) }
            }
            for _ in 0..<Self.downloads { start() }
            for await fileId in group {
                if let fileId {
                    attached += 1
                    // (Not translated by themselves, as single new papers may be: dozens would be, at the user's cost.)
                    if model.library === library { model.ocr.recognizeIfScanned(fileId: fileId) }
                }
                start()
            }
        }
        guard model.library === library else { return }
        model.importer.indexFulltext()
        let failed = wanted.count - attached
        model.toasts.show(failed == 0 ? String(localized: "已下载 \(attached) 篇 PDF") : String(localized: "已下载 \(attached) 篇 PDF，\(failed) 篇未能下载，可稍后手动添加"),
                          systemImage: attached == 0 ? "exclamationmark.triangle" : "arrow.down.doc")
    }

    /// The first of the copies that can be had. Returns the file's id.
    nonisolated private static func fetch(_ pdfs: [URL], for itemId: String, into library: Library, mailto: String, rename: Bool) async -> String? {
        for url in pdfs {
            guard let file = try? await OpenAccessPDF.download(url, mailto: mailto) else { continue }
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            if case .added(let id)? = try? library.addFiles([file], toItem: itemId, autoRename: rename).first { return id }
            return nil
        }
        return nil
    }
}

// MARK: Actions

extension AppModel {
    func chooseReferencePDFs(for itemId: String) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.pdf]
        panel.prompt = String(localized: "添加")
        panel.message = String(localized: "选择「\(snapshot.items[itemId]?.title ?? "")」的参考文献 PDF，可多选")
        let group = sidebarSelection.groupId
        present(panel) { [weak self] in self?.importer.importReferences(panel.urls, of: itemId, toGroup: group) }
    }

    /// Takes links away; the papers stay.
    func unlink(_ links: Set<PaperLink>) {
        guard !links.isEmpty else { return }
        perform {
            for (group, links) in Dictionary(grouping: links, by: { PaperLink.Group(itemId: $0.itemId, kind: $0.kind) }) {
                try library.unlink(group.itemId, from: links.map(\.relatedId), as: group.kind)
            }
            selectedLinks = []
            selectedItemIDs = []
            toasts.show(String(localized: "已移除关联，论文仍在文献库中"), systemImage: "minus.circle")
        }
    }
}
