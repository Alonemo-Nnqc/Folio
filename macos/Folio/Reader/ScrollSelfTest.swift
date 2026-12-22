#if DEBUG
import AppKit
import PDFKit

/// `-FolioPreviewOpenReader <title> -FolioScrollSelfTest <log>`, with script/trackpad-scroll.swift sending two-finger scrolls to this process:
/// how far the pages go each second, first with nothing running, then while translations report progress. They must go as far.
///   -FolioScrollTranslate <service>   that service really translates the paper, and another one beside it
///   -FolioScrollReopen YES            the paper is closed and opened again while they run
@MainActor
enum ScrollSelfTest {
    static func run(model: AppModel, fileId: String, log: String) {
        Task {
            @MainActor func write(_ line: String) { SimulatedDrop.append(line + "\n", to: log) }
            let defaults = UserDefaults.standard
            try? await Task.sleep(for: .seconds(3))
            guard var reader = model.readers.reader(for: fileId), let item = model.snapshot.files[fileId]?.itemId else { return write("FAIL no reader") }
            let parallel = defaults.string(forKey: "FolioScrollParallel")
            var inParallel = false
            @MainActor func pane() -> PDFView? { inParallel ? reader.parallelPDFView : reader.pdfView }
            // `-FolioScrollList YES`: over the library's list, whose rows follow the translations.
            let overList = defaults.bool(forKey: "FolioScrollList")
            @MainActor func front() -> NSWindow? { overList ? AppDelegate.shared.libraryWindowController.window : reader.window }
            @MainActor func pages() -> NSScrollView? { overList ? AppDelegate.shared.libraryWindowController.listScrollViewForTest : pane()?.documentView?.enclosingScrollView }
            /// In front, larger than the window both ways; tells the script where to scroll.
            @MainActor func aim() async {
                guard let window = front() else { return }
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
                if !overList, let pane = pane() {
                    pane.autoScales = false
                    pane.scaleFactor = pane.scaleFactorForSizeToFit * 1.6
                }
                try? await Task.sleep(for: .seconds(1))
                guard let scroll = pages() else { return }
                let inWindow = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
                let middle = window.convertPoint(toScreen: inWindow)
                let top = NSScreen.screens.first?.frame.maxY ?? 0
                write("SCROLL \(getpid()) \(Int(middle.x)) \(Int(top - middle.y)) \(window.windowNumber) \(Int(inWindow.x)) \(Int(window.frame.height - inWindow.y))")
                let hit = window.contentView?.superview?.hitTest(inWindow)
                write("hit \(hit.map { String(describing: type(of: $0)) } ?? "nil"), recognizers \(scroll.gestureRecognizers.map { String(describing: type(of: $0)) })")
            }
            @MainActor func state() -> String {
                let names = ["possible", "began", "changed", "ended", "cancelled", "failed"]
                return (pages()?.gestureRecognizers.first).map { "\($0.isEnabled ? "" : "off ")\(names.indices.contains($0.state.rawValue) ? names[$0.state.rawValue] : "?")" } ?? "none"
            }
            /// Every recognizer in the app that is in the middle of a gesture.
            @MainActor func busyRecognizers() -> String {
                var found: [String] = []
                @MainActor func walk(_ view: NSView, _ window: NSWindow) {
                    for recognizer in view.gestureRecognizers where recognizer.state != .possible {
                        found.append("\(type(of: recognizer)) \(recognizer.state.rawValue) in \(type(of: view)) of window \(window.windowNumber)\(window.isVisible ? "" : " (gone)")")
                    }
                    view.subviews.forEach { walk($0, window) }
                }
                for window in NSApp.windows { if let root = window.contentView?.superview ?? window.contentView { walk(root, window) } }
                return found.isEmpty ? "none" : found.joined(separator: "; ")
            }
            var delivered = (scroll: 0, gesture: 0)
            let monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .gesture]) { event in
                if event.type == .scrollWheel { delivered.scroll += 1 } else { delivered.gesture += 1 }
                return event
            }
            defer { monitor.map(NSEvent.removeMonitor) }
            @MainActor func windows() {
                write("windows: " + NSApp.windows.filter(\.isVisible).map { "\(type(of: $0)) \(Int($0.frame.width))×\(Int($0.frame.height)) level \($0.level.rawValue)" }.joined(separator: "; "))
            }
            /// Points the pages moved in each second, across and down.
            @MainActor func measure(_ name: String, seconds: Int, until done: () -> Bool = { false }) async -> [(x: Int, y: Int)] {
                var each: [(x: Int, y: Int)] = []
                while each.count < seconds, !done() {
                    var last = pages()?.contentView.bounds.origin ?? .zero, x: CGFloat = 0, y: CGFloat = 0, longest = 0.0
                    for _ in 0..<50 {
                        let before = Date()
                        try? await Task.sleep(for: .milliseconds(20))
                        longest = max(longest, Date().timeIntervalSince(before))
                        let now = pages()?.contentView.bounds.origin ?? .zero
                        x += abs(now.x - last.x); y += abs(now.y - last.y)
                        last = now
                    }
                    each.append((Int(x), Int(y)))
                    if longest > 0.1 { write(String(format: "  main thread held %.0f ms", longest * 1000)) }
                }
                write("  busy recognizers: \(busyRecognizers()); events \(delivered.scroll) scroll, \(delivered.gesture) gesture; scroll view \(pages().map { String(UInt(bitPattern: ObjectIdentifier($0)), radix: 16) } ?? "-")")
                write("\(name) [\(state())]: " + each.map { "\($0.x)/\($0.y)" }.joined(separator: " "))
                return each
            }
            // `-FolioScrollParallel still|replaced`: the swipes are over the other pane, whose PDF is replaced every two
            // seconds in the second half, as the preview of a running translation is.
            if parallel != nil {
                reader.showParallelForTest(reader.fileURLForTest)
                inParallel = true
                try? await Task.sleep(for: .seconds(1))
            }
            await aim()
            windows()
            try? await Task.sleep(for: .seconds(1))
            let quiet = await measure("nothing running", seconds: 12)

            let other = model.snapshot.items.values.first { candidate in
                candidate.id != item && !candidate.isTrashed && model.snapshot.files(of: candidate.id).contains { $0.isPDF && $0.translationOf == nil }
            }
            var ticking: Task<Void, Never>?
            // `-FolioScrollControl YES`: all the same, with nothing translating.
            let control = defaults.bool(forKey: "FolioScrollControl")
            if control {
            } else if let service = defaults.string(forKey: "FolioScrollTranslate") {
                model.settings.translationService = service
                model.settings.translationOptions.ignoreCache = true
                let files = [fileId] + (other.flatMap { model.snapshot.files(of: $0.id).first { $0.isPDF && $0.translationOf == nil }?.id }.map { [$0] } ?? [])
                model.translations.start(fileIds: files)
            } else {
                var fraction = 0.0
                ticking = Task {
                    while !Task.isCancelled {
                        fraction += 0.001
                        for id in [item, other?.id ?? item] {
                            model.translations.previewJob(itemId: id, fileId: fileId, stage: "翻译段落 \(Int(fraction * 1000))/1000", fraction: fraction)
                        }
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                }
            }
            while !control, model.translations.jobs[item] == nil { try? await Task.sleep(for: .milliseconds(50)) }
            if defaults.bool(forKey: "FolioScrollReopen") {
                // `-FolioScrollMidway YES`: in the middle of a swipe; otherwise with the fingers off the trackpad.
                if !defaults.bool(forKey: "FolioScrollMidway") {
                    write("PAUSE")
                    try? await Task.sleep(for: .seconds(2))
                }
                reader.window?.performClose(nil)
                try? await Task.sleep(for: .seconds(1))
                model.open(fileId: fileId, mode: .reader)
                try? await Task.sleep(for: .seconds(3))
                guard let again = model.readers.reader(for: fileId) else { return write("FAIL not opened again") }
                reader = again
                await aim()
            }
            // `-FolioScrollSheet rest|swipe`: 翻译全文… opened, two fingers resting on its form (or scrolling it), and 开始翻译
            // clicked with them still there. The sheet goes; the swipes after it are over the pages.
            if let fingers = defaults.string(forKey: "FolioScrollSheet") {
                write("PAUSE")
                try? await Task.sleep(for: .seconds(1))
                model.activeSheet = .translate(fileIds: [fileId])
                try? await Task.sleep(for: .seconds(2))
                guard let sheet = reader.window?.attachedSheet else { return write("FAIL no sheet") }
                let inSheet = NSPoint(x: sheet.frame.width / 2, y: sheet.frame.height / 2)
                let on = sheet.convertPoint(toScreen: inSheet)
                write("\(fingers == "rest" ? "REST" : "SCROLL") \(getpid()) \(Int(on.x)) \(Int((NSScreen.screens.first?.frame.maxY ?? 0) - on.y)) \(sheet.windowNumber) \(Int(inSheet.x)) \(Int(inSheet.y))")
                try? await Task.sleep(for: .milliseconds(2300))
                model.activeSheet = nil
                try? await Task.sleep(for: .seconds(1))
                write("sheet gone: \(reader.window?.attachedSheet == nil)")
                await aim()
            }
            windows()
            let replacing = Task {
                guard parallel == "replaced" else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(2030))
                    if !Task.isCancelled { reader.replaceParallelForTest(reader.fileURLForTest) }
                }
            }
            let busy = await measure("translating \(model.translations.jobs.count)", seconds: defaults.string(forKey: "FolioScrollTranslate") == nil ? 16 : 40) { !control && model.translations.jobs[item] == nil }
            windows()
            replacing.cancel()
            ticking?.cancel()
            model.translations.cancelAll()
            func mean(_ values: [Int]) -> Double { Double(values.reduce(0, +)) / Double(max(values.count, 1)) }
            for (name, axis) in [("down", \(x: Int, y: Int).y), ("across", \(x: Int, y: Int).x)] {
                let before = mean(quiet.map { $0[keyPath: axis] }), during = mean(busy.map { $0[keyPath: axis] })
                write((before > 50 && during > before * 0.7 ? "ok   " : "FAIL ") + "the pages scroll as far \(name) while translating (\(Int(before)) → \(Int(during)))")
            }
            write("DONE")
        }
    }
}
#endif
