import AppKit
import FolioCore
import FolioTranslate
import Observation

extension Notification.Name {
    /// A file's text was recognised and the file replaced (`userInfo["fileId"]`): readers showing it load it again.
    static let folioFileRecognized = Notification.Name("FolioFileRecognized")
}

/// 扫描件识别 (OCR-01): scanned PDFs get an invisible text layer (Vision, Chinese and English) so they can be selected,
/// searched, translated and their metadata found. One file at a time; a new scan is queued by itself after import,
/// others from the reader's banner or the file's menu. The file is replaced in place once the result is checked
/// (`PDFTextRecognizer`); the original is kept in `.ocr-backup/` until the new one is in place.
@MainActor @Observable
final class OCRCoordinator {
    struct Progress: Equatable {
        var done = 0
        var total = 0
        var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }
    }

    /// Files queued or being recognised, with how far they are.
    private(set) var jobs: [String: Progress] = [:]
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var queue: [String] = []
    /// Files the user asked to recognise (the banner, the menu): every page with a picture is read when none looks like a
    /// scan, and what went wrong is said. The others were queued by themselves after import.
    @ObservationIgnored private var asked: Set<String> = []
    /// Files that have text, with a few scanned pages among it: only pages that turn out to be pages of text are taken.
    @ObservationIgnored private var mixed: Set<String> = []
    @ObservationIgnored private var textless: [String: (Version, Bool)] = [:]
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var current: (fileId: String, task: Task<PDFTextRecognizer.Summary, Error>)?
    /// Cache the version on disk, not the database hash (the latter is updated after OCR).
    @ObservationIgnored private var scanned: [String: (Version, Bool)] = [:]
    /// Those waiting for a file to be done (整篇翻译 of a scan), and who follows its progress.
    private struct Waiter {
        let done: CheckedContinuation<Void, Error>
        let progress: (Progress) -> Void
    }
    @ObservationIgnored private var waiters: [String: [UUID: Waiter]] = [:]

    init(model: AppModel) {
        self.model = model
    }

    func isRecognizing(_ fileId: String) -> Bool { jobs[fileId] != nil }

    /// Whether the file is a scan without text (looked at off the main thread, remembered per file version).
    func isScanned(fileId: String) async -> Bool { await detect(fileId: fileId, mixedPages: false) }

    /// Whether a file that is no scan has pages without text (a letter, an appendix, or a whole-page picture).
    func hasPagesWithoutText(fileId: String) async -> Bool { await detect(fileId: fileId, mixedPages: true) }

    private func detect(fileId: String, mixedPages: Bool) async -> Bool {
        guard let model else { return false }
        let library = model.library
        for _ in 0..<2 {
            guard !Task.isCancelled, model.library === library,
                  let file = try? library.file(fileId), file.isPDF else { return false }
            let url = library.fileURL(for: file)
            guard let version = Version(url) else { return false }
            if let (previous, result) = mixedPages ? textless[fileId] : scanned[fileId], previous == version { return result }
            let result = await Task.detached(priority: .utility) {
                mixedPages ? ScannedPDF.hasPagesWithoutText(url) : ScannedPDF.isScanned(url)
            }.value
            // Metadata retrieval can rename the file, or another OCR job can replace it while it is inspected.
            guard !Task.isCancelled, model.library === library, Version(url) == version else { continue }
            if mixedPages { textless[fileId] = (version, result) }
            else { scanned[fileId] = (version, result) }
            return result
        }
        return false
    }

    /// Recognises the scanned pages of a file that otherwise has text, before it is translated. Nothing to read on them
    /// (pictures) is no failure; the pages are not looked at again.
    func recognizeScannedPages(fileId: String, progress: @escaping (Progress) -> Void = { _ in }) async {
        guard let library = model?.library, let file = try? library.file(fileId), let version = Version(library.fileURL(for: file)) else { return }
        if jobs[fileId] == nil { mixed.insert(fileId) }
        do { try await recognizeAndWait(fileId: fileId, progress: progress) } catch {
            if error as? OCRError == .noTextFound { textless[fileId] = (version, false) }
        }
    }

    /// After import: a scan is recognised by itself (its metadata is looked for again afterwards).
    func recognizeIfScanned(itemId: String) {
        // Import already committed; the UI snapshot may still be on its previous revision.
        if let files = try? model?.library.files(ofItem: itemId) {
            for file in files where file.isPDF { recognizeIfScanned(fileId: file.id) }
        }
    }

    func recognizeIfScanned(fileId: String) {
        Task {
            if await isScanned(fileId: fileId) { recognize(fileId: fileId, asked: false) }
        }
    }

    /// Queues a file (the reader's banner, 识别文字（OCR）).
    func recognize(fileId: String, asked isAsked: Bool = true) {
        if isAsked { asked.insert(fileId) }
        guard jobs[fileId] == nil else { return }
        jobs[fileId] = Progress()
        queue.append(fileId)
        startIfNeeded()
    }

    /// Recognises the file (or waits for it, when it is already queued) and returns once it has been replaced.
    /// `progress` follows the pages. Throws what made recognition fail.
    func recognizeAndWait(fileId: String, progress: @escaping (Progress) -> Void = { _ in }) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                waiters[fileId, default: [:]][id] = Waiter(done: continuation, progress: progress)
                if let current = jobs[fileId] { progress(current) }
                recognize(fileId: fileId, asked: false)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let waiter = self.waiters[fileId]?.removeValue(forKey: id) else { return }
                waiter.done.resume(throwing: CancellationError())
            }
        }
    }

    private func finish(_ fileId: String, _ error: Error?) {
        for waiter in (waiters.removeValue(forKey: fileId) ?? [:]).values {
            if let error { waiter.done.resume(throwing: error) } else { waiter.done.resume() }
        }
    }

    func cancel(fileId: String) {
        queue.removeAll { $0 == fileId }
        if current?.fileId == fileId {
            current?.task.cancel()
            return // Keep the active entry until its worker has stopped and cleaned up.
        }
        jobs[fileId] = nil
        asked.remove(fileId)
        mixed.remove(fileId)
        finish(fileId, CancellationError())
    }

    private func startIfNeeded() {
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task { [weak self] in
            while let self, !self.queue.isEmpty {
                let fileId = self.queue.removeFirst()
                await self.run(fileId)
            }
            self?.worker = nil
        }
    }

    private func run(_ fileId: String) async {
        defer { current = nil; jobs[fileId] = nil; asked.remove(fileId); mixed.remove(fileId) }
        guard let model else { finish(fileId, CocoaError(.fileNoSuchFile)); return }
        let library = model.library
        guard let file = try? library.file(fileId), file.isPDF else { finish(fileId, CocoaError(.fileNoSuchFile)); return }
        let url = library.fileURL(for: file)
        let force = asked.contains(fileId)
        let onlyText = mixed.contains(fileId) && !force
        let temp = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).folio-ocr.pdf")
        let original = Version(url)
        let task = Task.detached(priority: .utility) {
            try await PDFTextRecognizer.recognize(input: url, output: temp, force: force, onlyPagesOfText: onlyText) { done, total in
                Task { @MainActor [weak self] in
                    guard let self, self.jobs[fileId] != nil else { return }
                    let progress = Progress(done: done, total: total)
                    self.jobs[fileId] = progress
                    self.waiters[fileId]?.values.forEach { $0.progress(progress) }
                }
            }
        }
        current = (fileId, task)
        do {
            _ = try await task.value
            guard !task.isCancelled, model.library === library else { throw CancellationError() }
            guard let live = try library.file(fileId), try library.item(live.itemId)?.isTrashed == false else { throw CocoaError(.fileNoSuchFile) }
            let destination = library.fileURL(for: live)
            // Keep edits made while Vision was working. Renaming the same file is fine; a different on-disk version isn't.
            guard model.readers.reader(for: fileId)?.save() != false, let original, Version(destination) == original else {
                throw OCRError.sourceChanged
            }
            try Self.replace(destination, with: temp, backupFolder: library.root.appending(path: ".ocr-backup"), name: fileId)
            scanned[fileId] = nil
            textless[fileId] = nil
            jobs[fileId] = nil
            NotificationCenter.default.post(name: .folioFileRecognized, object: nil, userInfo: ["fileId": fileId, "url": destination])
            // Fingerprint and full-text index follow the new file; a paper still without metadata is looked up again.
            model.importer.refreshChangedFiles()
            if model.settings.autoRetrieveOnImport, let item = model.snapshot.items[live.itemId], item.kind == .standalone, item.metadataState != .pending {
                model.importer.retrieve(itemId: item.id)
            }
            let quiet = waiters[fileId]?.isEmpty == false
            finish(fileId, nil)
            if !quiet { model.toasts.show(String(localized: "已识别「\(file.fileName)」的文字"), systemImage: "text.viewfinder") }
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: temp)
            finish(fileId, CancellationError())
        } catch {
            try? FileManager.default.removeItem(at: temp)
            let quiet = waiters[fileId]?.isEmpty == false
            finish(fileId, error)
            // A file recognised by itself that turned out to have no text on it (photos, plates) is nobody's trouble.
            let expected = error as? OCRError == .noTextFound || error as? OCRError == .nothingToRecognize
            if !quiet, asked.contains(fileId) || !expected { model.toasts.show(String(localized: "无法识别「\(file.fileName)」的文字：\(error.localizedDescription)"), systemImage: "exclamationmark.triangle") }
        }
    }

    nonisolated struct Version: Equatable {
        let volume: UInt64, inode: UInt64, size: UInt64
        let modified: Date

        init?(_ url: URL) {
            guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let volume = a[.systemNumber] as? NSNumber, let inode = a[.systemFileNumber] as? NSNumber,
                  let size = a[.size] as? NSNumber, let date = a[.modificationDate] as? Date else { return nil }
            (self.volume, self.inode, self.size, self.modified) = (volume.uint64Value, inode.uint64Value, size.uint64Value, date)
        }
    }

    /// The original goes to the backup folder first, the new file takes its place, and the backup is removed once
    /// that worked (it is put back if it did not).
    nonisolated static func replace(_ url: URL, with new: URL, backupFolder: URL, name: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: backupFolder, withIntermediateDirectories: true)
        let backup = backupFolder.appending(path: "\(name).pdf")
        try? fm.removeItem(at: backup)
        try fm.copyItem(at: url, to: backup)
        do {
            _ = try fm.replaceItemAt(url, withItemAt: new)
        } catch {
            if !fm.fileExists(atPath: url.path) { try? fm.copyItem(at: backup, to: url) }
            throw error
        }
        try? fm.removeItem(at: backup)
        if (try? fm.contentsOfDirectory(atPath: backupFolder.path))?.isEmpty == true { try? fm.removeItem(at: backupFolder) }
    }
}
