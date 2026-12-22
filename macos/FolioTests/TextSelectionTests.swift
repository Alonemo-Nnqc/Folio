import AppKit
import CoreText
import FolioTranslate
import PDFKit
import Testing

/// Selecting text with the mouse in the reader's PDF view: real events on a page of two columns.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct TextSelectionTests {
    private static let lines = 12, leading = 14.0, size = 10.0, columns = [60.0, 320.0], top = 700.0

    /// Two columns whose lines are drawn across (as some programs do), a running head and a page number.
    private static func document(pages: Int = 2, withText: Bool = true) throws -> PDFDocument {
        let data = NSMutableData(), consumer = try #require(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        let font = CTFontCreateWithName("Times-Roman" as CFString, size, nil)
        func draw(_ text: String, _ x: Double, _ y: Double) {
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])), context)
        }
        for page in 1...pages {
            context.beginPDFPage(nil)
            if withText {
                draw("A paper about selecting text", 230, 750)
                for line in 0..<lines { for (c, x) in columns.enumerated() { draw(text(page, c, line), x, top - Double(line) * leading) } }
                draw("\(page)", 304, 40)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return try #require(PDFDocument(data: data as Data))
    }

    private static func text(_ page: Int, _ column: Int, _ line: Int) -> String {
        "page \(page) column \(column + 1) line \(["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"][line]) goes on until here"
    }

    private final class SelectableView: SelectablePDFView {
        var finished = 0
        override func finishedSelecting() {
            super.finishedSelecting()
            finished += 1
        }
    }

    private final class Reader {
        let view = SelectableView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)

        init(_ document: PDFDocument) {
            window.isReleasedWhenClosed = false
            window.contentView?.addSubview(view)
            view.document = document
            view.displayMode = .singlePageContinuous
            view.autoScales = true
            view.layoutDocumentView()
        }

        func event(_ type: NSEvent.EventType, _ x: Double, _ y: Double, page: Int = 0, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            let at = view.convert(view.convert(NSPoint(x: x, y: y), from: view.document!.page(at: page)!), to: nil)
            return NSEvent.mouseEvent(with: type, location: at, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }

        func drag(from: (Double, Double), to: (Double, Double), page: Int = 0, through steps: Int = 6, clicks: Int = 1) {
            view.mouseDown(with: event(.leftMouseDown, from.0, from.1, clicks: clicks))
            for k in 1...steps {
                let t = Double(k) / Double(steps)
                if page == 0 { view.mouseDragged(with: event(.leftMouseDragged, from.0 + (to.0 - from.0) * t, from.1 + (to.1 - from.1) * t)) }
            }
            view.mouseDragged(with: event(.leftMouseDragged, to.0, to.1, page: page))
            view.mouseUp(with: event(.leftMouseUp, to.0, to.1, page: page))
        }

        func click(_ x: Double, _ y: Double, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []) {
            for count in 1...clicks {
                view.mouseDown(with: event(.leftMouseDown, x, y, clicks: count, modifiers: modifiers))
                view.mouseUp(with: event(.leftMouseUp, x, y, clicks: count, modifiers: modifiers))
            }
        }
    }

    private func y(_ line: Int) -> Double { Self.top - Double(line) * Self.leading + 3 }

    @Test func aDragStaysInItsColumnAndEveryLineIsAsHigh() throws {
        let reader = Reader(try Self.document())
        reader.drag(from: (58, y(2)), to: (262, y(5)))
        let selected = try #require(reader.view.selectedText)
        #expect(selected.lines == (2...5).map { Self.text(1, 0, $0) }.joined(separator: "\n"))
        let boxes = try #require(selected.parts.first).quads.map(\.bounds)
        #expect(boxes.count == 4 && boxes.allSatisfy { abs($0.height - boxes[0].height) < 0.01 && abs($0.minX - 60) < 1 })
        #expect(reader.view.finished == 1)
        // On screen the lines meet: no gap and no overlap.
        let shown = reader.view.selection.quads(on: try #require(reader.view.document?.page(at: 0))).map(\.bounds)
        for (upper, lower) in zip(shown, shown.dropFirst()) { #expect(abs(upper.minY - lower.maxY) < 0.01) }
        // The other way round it is the same.
        reader.drag(from: (262, y(5)), to: (58, y(2)))
        #expect(reader.view.selectedText?.lines == selected.lines)
    }

    @Test func aLineDraggedUnevenlyIsOnlyThatLine() throws {
        let reader = Reader(try Self.document())
        // Up and down by as much as the letters are high.
        reader.view.mouseDown(with: reader.event(.leftMouseDown, 321, y(4)))
        for (x, dy) in [(350.0, 3.0), (380, -4), (420, 5), (460, -3)] {
            reader.view.mouseDragged(with: reader.event(.leftMouseDragged, x, y(4) + dy))
            #expect(reader.view.selection.quads(on: reader.view.document!.page(at: 0)!).count == 1)
        }
        reader.view.mouseUp(with: reader.event(.leftMouseUp, 460, y(4)))
        #expect(Self.text(1, 1, 4).hasPrefix(try #require(reader.view.selectedText?.lines)))
    }

    @Test func clicksSelectWordsAndLinesAndShiftExtends() throws {
        let reader = Reader(try Self.document())
        reader.click(90, y(1), clicks: 2)
        #expect(reader.view.selectedText?.text == "column")
        reader.click(90, y(1), clicks: 3)
        #expect(reader.view.selectedText?.text == Self.text(1, 0, 1))
        reader.click(90, y(1))
        #expect(reader.view.selectedText == nil && !reader.view.hasSelectedText)
        reader.click(58, y(1))
        reader.click(262, y(2), modifiers: .shift)
        // (A click that selected nothing leaves nothing to extend.)
        #expect(reader.view.selectedText == nil)
        reader.drag(from: (58, y(1)), to: (120, y(1)))
        reader.click(262, y(2), modifiers: .shift)
        #expect(reader.view.selectedText?.lines == [Self.text(1, 0, 1), Self.text(1, 0, 2)].joined(separator: "\n"))
    }

    @Test func fromPageToPageWithoutTheRunningHeadAndThePageNumber() throws {
        let reader = Reader(try Self.document())
        reader.drag(from: (318, y(11)), to: (262, y(0)), page: 1)
        #expect(reader.view.selectedText?.lines == [Self.text(1, 1, 11), Self.text(2, 0, 0)].joined(separator: "\n"))
        reader.view.selectAll(nil)
        #expect(reader.view.selectedText?.parts.count == 2)
    }

    /// What is copied, and what apps that ask PDFKit for the selected text get.
    @Test func theSameWordsForPDFKit() async throws {
        let reader = Reader(try Self.document())
        reader.drag(from: (318, y(2)), to: (560, y(3)))
        try await Task.sleep(for: .milliseconds(50))
        let shared = try #require(reader.view.currentSelection)
        #expect(shared.string?.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) } == [Self.text(1, 1, 2), Self.text(1, 1, 3)])
        #expect(shared.color == .clear)
        let pasteboard = NSPasteboard(name: .init("FolioTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        #expect(reader.view.writeSelection(to: pasteboard, types: [.string]))
        #expect(pasteboard.string(forType: .string) == "\(Self.text(1, 1, 2)) \(Self.text(1, 1, 3))")
    }

    @Test func aSearchHitIsShownAsTheSameKindOfSelection() throws {
        let document = try Self.document(), reader = Reader(document)
        let hit = try #require(document.findString("column 2 line four", withOptions: []).first)
        reader.view.select(hit)
        #expect(reader.view.selectedText?.lines == "column 2 line four")
        #expect(reader.view.selection.quads(on: document.page(at: 0)!).count == 1)
    }

    @Test func aPageWithoutTextIsLeftToPDFKit() throws {
        let reader = Reader(try Self.document(pages: 1, withText: false))
        // PDFKit waits for the next event itself.
        NSApplication.shared.postEvent(reader.event(.leftMouseUp, 100, 600), atStart: false)
        reader.view.mouseDown(with: reader.event(.leftMouseDown, 100, 600))
        reader.view.mouseUp(with: reader.event(.leftMouseUp, 100, 600))
        #expect(!reader.view.hasSelectedText)
    }

    /// PDFKit looks for form fields on scanned pages in the background, and asks the view for its document there.
    @Test func theDocumentIsReadOffTheMainThread() async throws {
        let reader = Reader(try Self.document(pages: 1))
        nonisolated(unsafe) let view: NSObject = reader.view
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                #expect(view.value(forKey: "document") is PDFDocument)
                done.resume()
            }
        }
    }

    @Test func anotherDocumentHasNothingSelected() throws {
        let reader = Reader(try Self.document())
        reader.view.selectAll(nil)
        #expect(reader.view.hasSelectedText)
        reader.view.document = try Self.document(pages: 1)
        #expect(!reader.view.hasSelectedText)
        #expect(reader.view.selection.isEmpty)
    }
}
