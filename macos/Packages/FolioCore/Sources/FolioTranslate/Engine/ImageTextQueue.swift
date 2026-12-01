import CoreGraphics
import Foundation

/// Reads the words in a page's pictures on threads of its own, a few pages at a time for the whole app.
///
/// Reading a page renders its pictures and waits for text recognition (up to a minute a picture): work that holds its
/// thread throughout. Done on Swift's shared threads (one per core), a few papers translating at once took them all,
/// and every translation stood still — batches the service had answered went unnoticed, no new batch started — until
/// the pictures were read. Here the waiting happens elsewhere, and papers translating side by side share one limit.
enum ImageTextQueue {
    /// Pages read at the same time, across all translations.
    static let width = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 3))

    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Folio image text"
        queue.maxConcurrentOperationCount = width
        queue.qualityOfService = .utility
        return queue
    }()

    /// The lines read from page `number` of the PDF at `url` (empty when cancelled before it was read).
    static func recognize(url: URL, number: Int, languages: [String], layout: PageLayout?) async -> [ImageText.Line] {
        await perform {
            CGPDFDocument(url as CFURL).map { ImageText.recognize(document: $0, number: number, languages: languages, layout: layout) } ?? []
        } ?? []
    }

    /// Runs `work`, which blocks its thread, on the queue; nil when the caller is cancelled first (the caller is
    /// answered at once, and work not yet started never starts).
    static func perform<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T? {
        let state = State<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let operation = BlockOperation()
                operation.addExecutionBlock { [unowned operation] in
                    guard !operation.isCancelled else { return }
                    state.finish(work())
                }
                // Runs once the operation is done, also when it was cancelled before it started.
                operation.completionBlock = { state.finish(nil) }
                guard state.begin(operation, continuation) else { return }
                queue.addOperation(operation)
            }
        } onCancel: {
            state.cancel()
        }
    }

    /// Resumes the caller exactly once, with the first result; cancels the operation when the caller is cancelled.
    private final class State<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var operation: Operation?
        private var continuation: CheckedContinuation<T?, Never>?
        private var cancelled = false

        /// False when the caller was cancelled before the operation was queued (the caller has been answered).
        func begin(_ operation: Operation, _ continuation: CheckedContinuation<T?, Never>) -> Bool {
            let wasCancelled = lock.withLock {
                if cancelled { return true }
                self.operation = operation
                self.continuation = continuation
                return false
            }
            if wasCancelled { continuation.resume(returning: nil) }
            return !wasCancelled
        }

        func finish(_ result: T?) {
            let waiting = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: result)
        }

        func cancel() {
            let operation = lock.withLock {
                cancelled = true
                return self.operation
            }
            operation?.cancel()
            // Not left waiting for a page being read now: its reading finishes on its own, unheard.
            finish(nil)
        }
    }
}
