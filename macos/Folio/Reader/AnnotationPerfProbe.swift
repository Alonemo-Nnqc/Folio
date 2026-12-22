#if DEBUG
import AppKit
import PDFKit

/// `-FolioAnnotationPerf <log>` (with `-FolioPreviewOpenReader <title>`): how long the interface stands still after an
/// annotation (issue #27). Highlights a line on a few pages, as the mouse would, one every 2.5 s (each is saved a moment
/// later), while a 10 ms heartbeat on the main thread notes the longest gap in each round: a gap is time the reader
/// could not scroll, click or draw. The file it annotates is changed: run it on a copy.
@MainActor
enum AnnotationPerfProbe {
    static func run(model: AppModel, fileId: String, log: String) {
        Task { @MainActor in
            @MainActor func write(_ line: String) { SimulatedDrop.append(line + "\n", to: log) }
            try? await Task.sleep(for: .seconds(2))
            guard let reader = model.readers.reader(for: fileId), let document = reader.pdfView.document,
                  let editor = reader.pdfView.editor else { return write("FAIL reader did not open") }
            write("pages \(document.pageCount)")
            let heartbeat = Heartbeat()
            var last: PDFAnnotation?
            for index in [0, document.pageCount / 3, document.pageCount * 2 / 3, document.pageCount - 1] {
                guard let page = document.page(at: index),
                      let line = page.selection(for: page.bounds(for: .mediaBox))?.selectionsByLine()
                        .first(where: { ($0.string ?? "").trimmingCharacters(in: .whitespaces).count > 10 }) else { continue }
                reader.pdfView.go(to: page)
                try? await Task.sleep(for: .milliseconds(300))
                heartbeat.reset()
                let start = CACurrentMediaTime()
                if let words = SelectedText(line) { editor.addMarkup(.highlight, for: words) }
                let add = CACurrentMediaTime() - start
                last = page.annotations.last { $0.type == "Highlight" }
                try? await Task.sleep(for: .seconds(2.5))
                write(String(format: "page %d: add %.0f ms, longest stall %.0f ms, stalls over 100 ms %d", index + 1, add * 1000,
                             heartbeat.longest * 1000, heartbeat.over100))
            }
            heartbeat.stop()
            // The last highlight selected, as a click would: its outline is drawn by the page's overlay.
            if let last {
                reader.pdfView.selectAnnotation(last)
                write("selected the last highlight")
            }
            write("done")
        }
    }

    /// A timer on the main thread every 10 ms: the longest time between two of its ticks.
    private final class Heartbeat {
        private var timer: Timer?
        private var last = CACurrentMediaTime()
        private(set) var longest: Double = 0
        private(set) var over100 = 0

        init() {
            let timer = Timer(timeInterval: 0.01, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        private func tick() {
            let now = CACurrentMediaTime(), gap = now - last
            last = now
            longest = max(longest, gap)
            if gap > 0.1 { over100 += 1 }
        }

        func reset() {
            last = CACurrentMediaTime()
            longest = 0
            over100 = 0
        }

        func stop() { timer?.invalidate() }
    }
}
#endif
