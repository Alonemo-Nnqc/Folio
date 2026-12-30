import AppKit
import FolioCore

/// Drives imports end to end: copying files in, metadata retrieval (max 4 at once), duplicate
/// prompts, network-recovery retries, full-text indexing and trash auto-purge.
final class ImportCoordinator {
    private weak var model: AppModel?
    var resolver: any MetadataResolving = UnavailableResolver()

    /// Bump when the metadata engine learns new sources: files that failed before get one more try.
    static let engineRevision = 3   // 2: CVF open access (CVPR / ICCV / WACV); 3: Zotero recognizer
    private let maxConcurrent = 4
    private let maxNetworkRetries = 3
    private var queue: [String] = []
    private var queued: Set<String> = []
    private var running = 0
    private var failedNames: [String] = []
    private var failureToastTask: Task<Void, Never>?
    private var indexing = false
    private var purgeTimer: Timer?
    private let networkMonitor = NetworkMonitor()
    private let prompter = DuplicatePrompter()
    /// PDFs added as a paper's references whose metadata is not known yet: one that turns out to be a paper the library
    /// has is that paper, without asking (REF-02).
    private var referenceImports: Set<String> = []

    init(model: AppModel) {
        self.model = model
    }

    private var library: Library? { model?.library }
    private var autoRename: Bool { model?.settings.autoRenameFiles ?? true }

    // MARK: Lifecycle

    func libraryDidLoad() {
        guard let snapshot = model?.snapshot else { return }
        let revisionKey = "metadataEngineRevision"
        let retryFailed = UserDefaults.standard.integer(forKey: revisionKey) < Self.engineRevision
        // Test instances must not mark the user's real library as already retried.
        if !UserDefaults.standard.bool(forKey: "FolioUITesting") {
            UserDefaults.standard.set(Self.engineRevision, forKey: revisionKey)
        }
        for item in snapshot.items.values where !item.isTrashed && item.kind == .standalone {
            let isPDF = snapshot.files(of: item.id).first?.isPDF ?? false
            switch item.metadataState {
            case .pending:
                enqueue(item.id)
            case .networkFailed where item.retryCount < maxNetworkRetries:
                enqueue(item.id)
            case .failed where retryFailed && isPDF:
                retrieve(itemId: item.id)
            default:
                break
            }
        }
        networkMonitor.onReconnect = { [weak self] in self?.retryNetworkFailures() }
        networkMonitor.start()
        indexFulltext()
        purgeTrashIfNeeded()
        purgeTimer?.invalidate()
        purgeTimer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.purgeTrashIfNeeded() }
        }
    }

    /// Called when the app becomes active: picks up PDFs edited elsewhere (FILE-08).
    func refreshChangedFiles() {
        guard let library else { return }
        Task {
            let changed = await Task.detached(priority: .utility) { (try? library.refreshFingerprints()) ?? [] }.value
            if !changed.isEmpty { indexFulltext() }
        }
    }

    // MARK: Importing (DND-01/02, META-01, DUP-01/02)

    /// Files go to `groupId`; a folder becomes a group in it (nil: at the top level), at `index` among its groups.
    func importFiles(_ urls: [URL], toGroup groupId: String?, index: Int? = nil) {
        guard let library, !urls.isEmpty else { return }
        // A package of a library is not a paper.
        if let package = urls.first(where: { $0.pathExtension.lowercased() == LibraryPackageInfo.fileExtension }) {
            model?.activeSheet = .packageImport(package)
            return
        }
        let folders = urls.filter(Self.isFolder)
        let files = urls.filter { url in !folders.contains(url) && FileManager.default.fileExists(atPath: url.path) }
        if folders.isEmpty, files.isEmpty {
            model?.toasts.show(String(localized: "没有找到可导入的文件"), systemImage: "doc.questionmark")
            return
        }
        Task {
            if !files.isEmpty {
                let outcomes = await Task.detached(priority: .userInitiated) { (try? library.importFiles(files, toGroup: groupId)) ?? [] }.value
                handle(outcomes, groupId: groupId)
            }
            var place = index
            for url in folders {
                await importFolder(url, parentId: groupId, index: place)
                place = place.map { $0 + 1 }
            }
        }
    }

    nonisolated static func isFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }

    private func importFolder(_ url: URL, parentId: String?, index: Int?) async {
        guard let model, let library else { return }
        let name = url.lastPathComponent
        guard let folder = await Task.detached(priority: .userInitiated, operation: { ImportFolder.scan(url) }).value else {
            model.toasts.show(String(localized: "「\(name)」中没有 PDF 或 Markdown 文件"), systemImage: "folder.badge.questionmark")
            return
        }
        if folder.fileCount > 20 { model.toasts.show(String(localized: "正在导入「\(name)」（\(folder.fileCount) 个文件）…"), systemImage: "folder.badge.plus") }
        do {
            let result = try await Task.detached(priority: .userInitiated) { try library.importFolder(folder, parentId: parentId, index: index) }.value
            handle(result.outcomes, groupId: result.groupId ?? parentId, folder: name)
            if let groupId = result.groupId { model.sidebarSelection = .group(groupId) }
        } catch {
            model.toasts.show(String(localized: "无法导入「\(name)」：\(error.localizedDescription)"), systemImage: "exclamationmark.triangle")
        }
    }

    /// `folder`: the name of the folder they were in; what came of them is said once, for all.
    private func handle(_ outcomes: [ImportOutcome], groupId: String?, folder: String? = nil) {
        guard let model else { return }
        if let folder { summarize(outcomes, folder: folder) }
        for outcome in outcomes {
            switch outcome {
            case .imported(let id, let isPDF):
                if isPDF {
                    // 设置 ▸ 检索 ▸ 添加 PDF 后自动检索元数据; when off the file waits for "重新检索元数据".
                    if model.settings.autoRetrieveOnImport {
                        enqueue(id)
                    } else {
                        try? library?.setMetadataState(.none, for: id)
                    }
                    indexFulltext()
                    // A scan gets its text recognised; its metadata is looked for again afterwards (OCR-01).
                    model.ocr.recognizeIfScanned(itemId: id)
                    model.translations.translateNewPaper(itemId: id)
                }
            case .duplicateFile, .duplicateInTrash, .failed:
                if folder != nil { continue }
                said(outcome, groupId: groupId)
            }
        }
    }

    private func said(_ outcome: ImportOutcome, groupId: String?) {
        guard let model else { return }
        switch outcome {
        case .imported: break
        case .duplicateFile(let existing, let addedToGroup):
            let title = model.snapshot.items[existing]?.title ?? ""
            if addedToGroup, let groupId, let name = model.snapshot.groupsById[groupId]?.name {
                model.toasts.show(String(localized: "已有该文献，已加入「\(name)」"), systemImage: "doc.on.doc")
            } else {
                model.toasts.show(String(localized: "已有该文献「\(title)」"), systemImage: "doc.on.doc")
            }
        case .duplicateInTrash(let existing):
            let title = model.snapshot.items[existing]?.title ?? ""
            prompter.askRestore(title: title) { [weak model] restore in
                if restore { model?.restoreItems([existing]) }
            }
        case .failed(let url, let reason):
            model.toasts.show(String(localized: "无法添加「\(url.lastPathComponent)」：\(reason)"), systemImage: "exclamationmark.triangle")
        }
    }

    private func summarize(_ outcomes: [ImportOutcome], folder: String) {
        guard let model else { return }
        var added = 0, known = 0, trashed: [String] = [], failed = 0
        for outcome in outcomes {
            switch outcome {
            case .imported: added += 1
            case .duplicateFile: known += 1
            case .duplicateInTrash(let id): trashed.append(id)
            case .failed: failed += 1
            }
        }
        var parts = [String(localized: "已导入「\(folder)」：\(added) 个文件")]
        if known > 0 { parts.append(String(localized: "\(known) 个已在文献库，已加入分组")) }
        if failed > 0 { parts.append(String(localized: "\(failed) 个无法添加")) }
        model.toasts.show(parts.joined(separator: String(localized: "，")), systemImage: failed > 0 ? "exclamationmark.triangle" : "folder.badge.plus")
        if let first = trashed.first {
            let title = model.snapshot.items[first]?.title ?? ""
            prompter.askRestore(title: trashed.count > 1 ? String(localized: "\(title) 等 \(trashed.count) 篇") : title) { [weak model] restore in
                if restore { model?.restoreItems(trashed) }
            }
        }
    }

    /// PDFs added as references of `itemId` (REF-02): papers of their own, linked to it. What the library has is linked only.
    func importReferences(_ urls: [URL], of itemId: String, toGroup groupId: String?) {
        guard let library, !urls.isEmpty else { return }
        Task {
            let outcomes = await Task.detached(priority: .userInitiated) { (try? library.importFiles(urls, toGroup: groupId)) ?? [] }.value
            guard let model, model.library === library else { return }
            var added: [String] = [], known: [String] = [], trashed: [String] = [], failed = 0
            for outcome in outcomes {
                switch outcome {
                case .imported(let id, _): added.append(id)
                case .duplicateFile(let id, _): known.append(id)
                case .duplicateInTrash(let id): trashed.append(id)
                case .failed: failed += 1
                }
            }
            referenceImports.formUnion(added)
            model.perform(String(localized: "无法添加参考文献")) { try library.link(itemId, to: added + known, as: .reference) }
            // Retrieval, OCR and the rest as for any import; what came of it is said here, once.
            handle(outcomes.filter { if case .imported = $0 { true } else { false } }, groupId: groupId)
            known.removeAll { $0 == itemId }
            var parts: [String] = []
            if !added.isEmpty || known.isEmpty { parts.append(String(localized: "已添加 \(added.count) 篇参考文献")) }
            if !known.isEmpty { parts.append(String(localized: "\(known.count) 篇已在文献库，已关联")) }
            if failed > 0 { parts.append(String(localized: "\(failed) 个无法添加")) }
            if !(added.isEmpty && known.isEmpty && failed == 0) {
                model.toasts.show(parts.joined(separator: String(localized: "，")), systemImage: failed > 0 ? "exclamationmark.triangle" : "text.book.closed")
            }
            if !added.isEmpty || !known.isEmpty { model.expandRequest = .init(itemId: itemId, kind: .reference) }
            if let first = trashed.first {
                let title = model.snapshot.items[first]?.title ?? ""
                prompter.askRestore(title: trashed.count > 1 ? String(localized: "\(title) 等 \(trashed.count) 篇") : title) { [weak model] restore in
                    guard restore, let model else { return }
                    model.restoreItems(trashed)
                    model.perform { try model.library.link(itemId, to: trashed, as: .reference) }
                }
            }
        }
    }

    func attachFiles(_ urls: [URL], to itemId: String) {
        guard let library else { return }
        let rename = autoRename
        Task {
            let outcomes = await Task.detached { (try? library.addFiles(urls, toItem: itemId, autoRename: rename)) ?? [] }.value
            guard let model, model.library === library else { return }
            let ids = outcomes.compactMap { if case .added(let id) = $0 { id } else { nil } }
            for id in ids { model.ocr.recognizeIfScanned(fileId: id) }
            let added = ids.count
            if outcomes.contains(where: { if case .duplicate = $0 { true } else { false } }) {
                model.toasts.show(String(localized: "已有该文献"), systemImage: "doc.on.doc")
            } else if added > 0 {
                model.toasts.show(added == 1 ? String(localized: "已添加文件") : String(localized: "已添加 \(added) 个文件"), systemImage: "paperclip")
            }
        }
    }

    // MARK: Retrieval (META-01…07)

    func retrieve(itemId: String) {
        guard let item = model?.snapshot.items[itemId] else { return }
        if item.kind == .standalone {
            try? library?.setMetadataState(.pending, for: itemId)
            enqueue(itemId)
        } else {
            refreshRegularItem(item)
        }
    }

    private func enqueue(_ id: String) {
        guard !queued.contains(id) else { return }
        queued.insert(id)
        queue.append(id)
        pump()
    }

    private func pump() {
        while running < maxConcurrent, !queue.isEmpty {
            let id = queue.removeFirst()
            running += 1
            Task {
                await resolveStandalone(id)
                running -= 1
                queued.remove(id)
                pump()
            }
        }
    }

    private func resolveStandalone(_ id: String) async {
        guard let model, let library, let item = model.snapshot.items[id] ?? (try? library.item(id)),
              item.kind == .standalone, let file = try? library.files(ofItem: id).first else { return }
        if item.metadataState != .pending { try? library.setMetadataState(.pending, for: id) }
        let url = library.fileURL(for: file)
        let resolver = self.resolver
        let result = await Task.detached(priority: .userInitiated) { await resolver.resolvePDF(at: url) }.value
        switch result {
        case .found(let metadata):
            apply(metadata, toStandalone: id)
        case .notFound:
            try? library.setMetadataState(.failed, for: id)
            reportFailure(item.title)
        case .networkError:
            try? library.setMetadataState(.networkFailed, for: id, incrementRetry: true)
            reportFailure(item.title)
        }
    }

    /// Turns a standalone file into an item, or asks what to do when the work already exists (DUP-03).
    func apply(_ metadata: Metadata, toStandalone id: String) {
        guard let model, let library else { return }
        let rename = autoRename
        do {
            switch try library.applyMetadata(metadata, toStandalone: id, autoRename: rename) {
            case .created:
                referenceImports.remove(id)
            case .duplicateItem(let existing) where referenceImports.remove(id) != nil:
                // Its PDF is kept where the paper had none.
                if try library.files(ofItem: existing).contains(where: \.isPDF) {
                    try library.discardStandalone(id, inFavourOf: existing)
                } else {
                    try library.mergeStandalone(id, intoItem: existing, autoRename: rename)
                }
            case .duplicateItem(let existing):
                let title = model.snapshot.items[existing]?.title ?? metadata.title
                try? library.setMetadataState(.none, for: id)
                prompter.askDuplicateItem(title: title) { [weak model] choice in
                    guard let model else { return }
                    model.perform {
                        switch choice {
                        case .attach: try model.library.mergeStandalone(id, intoItem: existing, autoRename: rename)
                        case .discard: try model.library.discardStandalone(id, inFavourOf: existing)
                        }
                    }
                }
            }
        } catch {
            model.toasts.show(String(localized: "无法创建条目：\(error.localizedDescription)"), systemImage: "exclamationmark.triangle")
        }
    }

    private func refreshRegularItem(_ item: Item) {
        guard let library else { return }
        let resolver = self.resolver
        let identifier = item.doi ?? item.arxivId ?? item.isbn
        let title = item.title
        let rename = autoRename
        model?.toasts.show(String(localized: "正在重新检索元数据…"), systemImage: "arrow.clockwise")
        Task {
            let result: RetrievalResult = await Task.detached {
                if let identifier, !identifier.isEmpty { return await resolver.resolve(identifier: identifier) }
                if let best = await resolver.search(title).first,
                   TitleNormalizer.similarity(best.title, title) >= 0.9 { return .found(best) }
                return .notFound
            }.value
            switch result {
            case .found(let metadata):
                model?.perform { try library.updateMetadata(item.id, metadata, autoRename: rename) }
                model?.toasts.show(String(localized: "元数据已更新"), systemImage: "checkmark.circle")
            case .notFound:
                model?.toasts.show(String(localized: "未检索到该条目的元数据"), systemImage: "questionmark.circle")
            case .networkError:
                model?.toasts.show(String(localized: "网络不可用，请稍后重试"), systemImage: "wifi.slash")
            }
        }
    }

    private func retryNetworkFailures() {
        guard let snapshot = model?.snapshot else { return }
        for item in snapshot.items.values where !item.isTrashed && item.kind == .standalone
            && item.metadataState == .networkFailed && item.retryCount < maxNetworkRetries {
            try? library?.setMetadataState(.pending, for: item.id)
            enqueue(item.id)
        }
    }

    /// Batches "not found" notices so a big import produces a single toast (META-04).
    private func reportFailure(_ name: String) {
        failedNames.append(name)
        failureToastTask?.cancel()
        failureToastTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            let names = self.failedNames
            self.failedNames = []
            let message = names.count == 1 ? String(localized: "未检索到「\(names[0])」的元数据，已保留为独立文件")
                : String(localized: "\(names.count) 个文件未检索到元数据，已保留为独立文件")
            self.model?.toasts.show(message, systemImage: "questionmark.circle")
        }
    }

    // MARK: Full-text index (SEARCH-04) and trash purge (TRASH-07)

    func indexFulltext() {
        guard !indexing, let library else { return }
        indexing = true
        Task {
            await Task.detached(priority: .utility) {
                let files = (try? library.filesNeedingFulltext()) ?? []
                var batch: [(fileId: String, text: String?)] = []
                for file in files {
                    // PDFKit autoreleases heavily; drain per file so memory is returned right away.
                    let text = autoreleasepool { PDFTextExtractor.fullText(of: library.fileURL(for: file)) }
                    batch.append((file.id, text))
                    if batch.count == 25 {
                        try? library.setFulltext(batch)
                        batch.removeAll()
                    }
                }
                try? library.setFulltext(batch)
            }.value
            indexing = false
            if !((try? library.filesNeedingFulltext()) ?? []).isEmpty { indexFulltext() }
        }
    }

    func purgeTrashIfNeeded() {
        guard let model, model.settings.autoPurgeTrash else { return }
        try? model.library.purgeTrash(olderThan: Date().addingTimeInterval(-30 * 24 * 3600))
    }
}
