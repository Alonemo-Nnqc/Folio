import CoreGraphics
import Foundation
import Testing
@testable import FolioTranslate

/// Reading the words in pictures for several papers at once (a batch translating side by side).
@Suite(.serialized) struct ImageTextQueueTests {
    /// A page with a figure (a picture of a labelled line) in the middle of it.
    static func figurePDF() throws -> URL {
        let figure = CGSize(width: 400, height: 120)
        let image = ScanSample.bitmap([
            ScanSample.Line(text: "Anomaly score", font: "Helvetica", size: 32, x: 30, y: 45),
        ], size: figure, jpeg: false)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.draw(image, in: CGRect(origin: CGPoint(x: 106, y: 400), size: figure))
        context.endPDFPage()
        context.closePDF()
        let url = FileManager.default.temporaryDirectory.appending(path: "folio-image-text-queue-\(UUID().uuidString).pdf")
        try (data as Data).write(to: url)
        return url
    }

    @Test func readsTheWordsInAPagesPictures() async throws {
        let url = try Self.figurePDF()
        defer { try? FileManager.default.removeItem(at: url) }
        let lines = await ImageTextQueue.recognize(url: url, number: 1, languages: ["en-US"], layout: nil)
        #expect(lines.contains { $0.text.localizedCaseInsensitiveContains("anomaly") })
    }

    /// Many pages read at once (three papers, four pages each, and more), each holding its thread: Swift's shared
    /// threads stay free, and a task that only waits a moment keeps its time. Read on those threads, as before, it
    /// waited for the pictures.
    @Test func manyPagesAtOnceLeaveTheSharedThreadsFree() async throws {
        let pages = 4 * ProcessInfo.processInfo.activeProcessorCount
        let clock = ContinuousClock()
        try await withThrowingTaskGroup(of: Duration?.self) { group in
            for _ in 0..<pages {
                group.addTask { _ = await ImageTextQueue.perform { Thread.sleep(forTimeInterval: 0.3) }; return nil }
            }
            // Started once the readers are under way: what a translation's batches and progress need to go on.
            group.addTask {
                try await Task.sleep(for: .milliseconds(100))
                let start = clock.now
                for _ in 0..<5 { try await Task.sleep(for: .milliseconds(20)) }
                return clock.now - start
            }
            var waited: Duration?
            for try await result in group { if let result { waited = result } }
            #expect(try #require(waited) < .seconds(1))
        }
    }

    @Test func onlyAFewPagesAreReadAtOnce() async {
        final class Count: @unchecked Sendable {
            let lock = NSLock()
            var now = 0, most = 0
        }
        let count = Count()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<(ImageTextQueue.width * 3) {
                group.addTask {
                    _ = await ImageTextQueue.perform {
                        count.lock.withLock { count.now += 1; count.most = max(count.most, count.now) }
                        Thread.sleep(forTimeInterval: 0.05)
                        count.lock.withLock { count.now -= 1 }
                    }
                }
            }
        }
        #expect(count.most <= ImageTextQueue.width)
    }

    @Test func cancellingAnswersAtOnceAndWaitingPagesNeverStart() async throws {
        final class Started: @unchecked Sendable {
            let lock = NSLock()
            var count = 0
        }
        let started = Started()
        let reading = Task {
            await withTaskGroup(of: Bool.self) { group in
                for _ in 0..<40 {
                    group.addTask {
                        await ImageTextQueue.perform {
                            started.lock.withLock { started.count += 1 }
                            Thread.sleep(forTimeInterval: 0.5)
                            return true
                        } != nil
                    }
                }
                return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
            }
        }
        try await Task.sleep(for: .milliseconds(100))
        let clock = ContinuousClock()
        let start = clock.now
        reading.cancel()
        let finished = await reading.value
        #expect(clock.now - start < .milliseconds(300))
        #expect(finished == 0)
        try await Task.sleep(for: .seconds(1))
        // The pages under way when cancelled, and at most one more round: not all forty.
        #expect(started.lock.withLock { started.count } <= ImageTextQueue.width * 2)
    }
}
