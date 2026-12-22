import AppKit
import FolioTranslate
import PDFKit

/// Words chosen on the page, and the boxes a highlight of them has, page by page.
struct SelectedText {
    struct Part {
        var page: PDFPage
        /// The words, a line of the page a line.
        var lines: String
        var quads: [SelectionLayout.Quad]
    }

    var parts: [Part]

    /// The words, a line of the page a line.
    var lines: String { parts.map(\.lines).joined(separator: "\n") }
    /// The words as one paragraph.
    var text: String { SelectionLayout.flowing(lines) }
    /// The page they start on (0 for the first).
    var pageIndex: Int { parts.first.flatMap { $0.page.document?.index(for: $0.page) } ?? 0 }
}

extension SelectedText {
    /// What PDFKit has selected, line by line as it sees them.
    init?(_ selection: PDFSelection?) {
        guard let selection, !(selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let lines = selection.selectionsByLine()
        parts = selection.pages.compactMap { page in
            let here = lines.filter { $0.pages.contains(page) }
            let quads = here.map { $0.bounds(for: page) }.filter { !$0.isEmpty && $0.width >= 0.5 }.map(SelectionLayout.Quad.init)
            return quads.isEmpty ? nil : Part(page: page, lines: here.compactMap(\.string).joined(separator: "\n"), quads: quads)
        }
        if parts.isEmpty { return nil }
    }
}

/// The text selected in a PDF view, kept in page space over any number of pages: neither drawing a page again, zooming, nor
/// a page that is not on screen changes it. What a drag covers is `SelectionLayout`'s to say. (On Windows: page-selection.mjs.)
final class TextSelection {
    /// Where a drag began or is.
    struct End {
        var page: Int
        var place: SelectionLayout.Place
    }

    private struct Drag { var anchor: End, focus: End; var unit: SelectionLayout.Unit }

    private unowned let view: PDFView
    private var drag: Drag? { didSet { version += 1 } }
    /// Changes with every change of what is selected.
    private(set) var version = 0
    /// Pages laid out, the last used at the end.
    private var layouts: [(page: PDFPage, layout: SelectionLayout?)] = []
    private static let mostPages = 40

    init(view: PDFView) { self.view = view }

    /// Another document, or a page of it changed.
    func forget() {
        layouts = []
        drag = nil
    }

    // MARK: The text of the pages

    /// The page's text laid out (some milliseconds the first time); nil when only PDFKit can tell what it says, and for a
    /// page without text.
    func layout(of page: PDFPage) -> SelectionLayout? {
        if let k = layouts.lastIndex(where: { $0.page === page }) {
            let known = layouts.remove(at: k)
            layouts.append(known)
            return known.layout
        }
        let layout = SelectionLayout(page: page).flatMap { $0.isEmpty ? nil : $0 }
        layouts.append((page, layout))
        if layouts.count > Self.mostPages { layouts.removeFirst() }
        return layout
    }

    private func layout(at index: Int) -> SelectionLayout? { view.document?.page(at: index).flatMap(layout) }

    // MARK: Selecting

    /// The page under a point of the view, or the nearest one, and the point in its space.
    private func locate(_ point: NSPoint) -> (index: Int, page: PDFPage, point: NSPoint)? {
        guard let page = view.page(for: point, nearest: true), let index = view.document?.index(for: page) else { return nil }
        return (index, page, view.convert(point, to: page))
    }

    /// Whether a point is on text, or close beside a line of it (from a margin, say).
    func isNearText(_ point: NSPoint) -> Bool {
        guard let page = view.page(for: point, nearest: false), let layout = layout(of: page) else { return false }
        let at = view.convert(point, to: page)
        guard let spot = layout.spot(x: at.x, y: at.y) else { return false }
        return spot.aside * view.scaleFactor <= 28 && spot.off * view.scaleFactor <= 6
    }

    /// A press on a page: `unit` is what it selects by. False where the page has no text of its own.
    func begin(at point: NSPoint, unit: SelectionLayout.Unit) -> Bool {
        guard let (index, page, at) = locate(point), let spot = layout(of: page)?.spot(x: at.x, y: at.y) else { return false }
        let end = End(page: index, place: spot.place)
        drag = Drag(anchor: end, focus: end, unit: unit)
        return true
    }

    /// The pointer has moved here, or Shift was held over a press.
    func extend(to point: NSPoint) {
        guard let anchor = drag?.anchor, let (index, page, at) = locate(point) else { return }
        // Over a page without text: as far as the nearest end of the one before.
        guard let spot = layout(of: page)?.spot(x: at.x, y: at.y, anchor: index == anchor.page ? anchor.place : nil, body: index != anchor.page) else { return }
        let focus = End(page: index, place: spot.place)
        if focus.page != drag?.focus.page || focus.place != drag?.focus.place { drag?.focus = focus }
    }

    /// Shift and an arrow key.
    func step(_ direction: SelectionLayout.Direction) {
        guard let drag, let page = view.document?.page(at: drag.focus.page), let place = layout(of: page)?.place(beside: drag.focus.place, direction) else { return }
        var anchor = drag.anchor
        if drag.unit != .letter, anchor.page == drag.focus.page, let range = range(at: anchor.page) {
            anchor.place = drag.anchor.place <= drag.focus.place ? range.lowerBound : range.upperBound
        }
        self.drag = Drag(anchor: anchor, focus: End(page: drag.focus.page, place: place), unit: .letter)
    }

    func select(_ range: Range<SelectionLayout.Place>, on page: PDFPage) {
        guard let index = view.document?.index(for: page) else { return }
        drag = Drag(anchor: End(page: index, place: range.lowerBound), focus: End(page: index, place: range.upperBound), unit: .letter)
    }

    /// The words PDFKit found: the letters where its characters stand. False when they are not on a page laid out here.
    func select(_ found: PDFSelection) -> Bool {
        guard let page = found.pages.first, let layout = layout(of: page) else { return false }
        var range: Range<SelectionLayout.Place>?
        for k in 0..<found.numberOfTextRanges(on: page) {
            let characters = found.range(at: k, on: page)
            for i in [characters.location, NSMaxRange(characters) - 1] where i >= 0 {
                guard let box = page.selection(for: NSRange(location: i, length: 1))?.bounds(for: page), !box.isEmpty,
                      let letter = layout.letter(x: box.midX, y: box.midY) else { continue }
                range = range.map { min($0.lowerBound, letter.lowerBound)..<max($0.upperBound, letter.upperBound) } ?? letter
            }
        }
        guard let range else { return false }
        select(range, on: page)
        return true
    }

    /// The whole document, from the first page with text to the last.
    func selectAll() {
        guard let document = view.document else { return }
        func end(_ pages: some Sequence<Int>, _ side: (Range<SelectionLayout.Place>) -> SelectionLayout.Place) -> End? {
            for index in pages { if let whole = layout(at: index)?.wholePage { return End(page: index, place: side(whole)) } }
            return nil
        }
        guard let first = end(0..<document.pageCount, \.lowerBound), let last = end((0..<document.pageCount).reversed(), \.upperBound) else { return }
        drag = Drag(anchor: first, focus: last, unit: .letter)
    }

    func clear() { if drag != nil { drag = nil } }

    // MARK: What is selected

    private var pages: ClosedRange<Int>? {
        drag.map { min($0.anchor.page, $0.focus.page)...max($0.anchor.page, $0.focus.page) }
    }

    var isEmpty: Bool {
        guard let pages else { return true }
        return pages.count == 1 && range(at: pages.lowerBound) == nil
    }

    private func range(at index: Int) -> Range<SelectionLayout.Place>? {
        guard let drag, let pages, pages.contains(index), let layout = layout(at: index) else { return nil }
        let (first, last) = drag.anchor.page <= drag.focus.page ? (drag.anchor, drag.focus) : (drag.focus, drag.anchor)
        if first.page == last.page {
            let a = layout.unit(drag.unit, around: first.place), b = layout.unit(drag.unit, around: last.place)
            return layout.range(min(a.lowerBound, b.lowerBound), max(a.upperBound, b.upperBound))
        }
        let place = index == first.page ? first.place : index == last.page ? last.place : nil
        let others = [index - 1, index + 1].filter(pages.contains).compactMap { self.layout(at: $0) }
        guard let whole = layout.wholeText(around: place, others: others) else { return nil }
        return layout.range(index == first.page ? layout.unit(drag.unit, around: first.place).lowerBound : whole.lowerBound,
                            index == last.page ? layout.unit(drag.unit, around: last.place).upperBound : whole.upperBound)
    }

    /// What is selected of a page, a box a line.
    func quads(on page: PDFPage) -> [SelectionLayout.Quad] {
        guard drag != nil, let index = view.document?.index(for: page), let range = range(at: index) else { return [] }
        return layout(of: page)?.quads(range) ?? []
    }

    /// The words and their boxes (every page is read for it: ask once).
    var selected: SelectedText? {
        guard let pages, let document = view.document else { return nil }
        let parts = pages.compactMap { index in range(at: index).flatMap { range in document.page(at: index).flatMap { words(range, on: $0) } } }
        return parts.isEmpty ? nil : SelectedText(parts: parts.flatMap(\.parts))
    }

    func words(_ range: Range<SelectionLayout.Place>, on page: PDFPage) -> SelectedText? {
        layout(of: page).map { SelectedText(parts: [.init(page: page, lines: $0.text(range), quads: $0.quads(range, marked: true))]) }
    }

    /// The same words as PDFKit counts them, for what asks PDFKit (VoiceOver, apps that read the selected text). Of a long
    /// selection only from where to where: looking up every letter of it takes PDFKit a while.
    var forPDFKit: PDFSelection? {
        guard let pages, let document = view.document else { return nil }
        if pages.count > 3 {
            guard let first = document.page(at: pages.lowerBound), let last = document.page(at: pages.upperBound),
                  let start = quads(on: first).first?.bounds, let end = quads(on: last).last?.bounds else { return nil }
            return document.selection(from: first, at: CGPoint(x: start.minX + 1, y: start.midY), to: last, at: CGPoint(x: end.maxX - 1, y: end.midY))
        }
        let selection = PDFSelection(document: document)
        for index in pages {
            guard let page = document.page(at: index) else { continue }
            let boxes = quads(on: page).map(\.bounds)
            guard let string = page.string as NSString?, !boxes.isEmpty else { continue }
            var ranges: [NSRange] = [], blank = false
            for i in 0..<string.length {
                let box = page.selection(for: NSRange(location: i, length: 1))?.bounds(for: page) ?? .zero
                if box.isEmpty || string.character(at: i) == 32 { blank = true; continue }
                if boxes.contains(where: { $0.contains(CGPoint(x: box.midX, y: box.midY)) }) {
                    // The space between two words chosen goes with them.
                    if let last = ranges.last, NSMaxRange(last) == i || blank && i - NSMaxRange(last) <= 2 { ranges[ranges.count - 1].length = i + 1 - last.location } else { ranges.append(NSRange(location: i, length: 1)) }
                }
                blank = false
            }
            for range in ranges { if let part = page.selection(for: range) { selection.add(part) } }
        }
        return selection.pages.isEmpty ? nil : selection
    }
}
