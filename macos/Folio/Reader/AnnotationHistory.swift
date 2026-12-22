import PDFKit

/// The annotations a document had when it was read from its file (or last written to it): what was changed here since can be
/// told from what another program changed in the file meanwhile, and neither side's work is lost when it is saved.
struct AnnotationHistory {
    private struct Mark {
        let annotation: PDFAnnotation
        let page: Int
        let state: State
    }

    /// What can be changed of an annotation, as far as it survives another program writing the file.
    private struct State {
        let type: String, contents: String, author: String
        let bounds: CGRect
        let places: [CGPoint]
        let colors: [CGFloat]
        let sizes: [CGFloat]

        init(_ annotation: PDFAnnotation) {
            type = annotation.type ?? ""
            contents = (annotation.contents ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            author = annotation.userName ?? ""
            bounds = annotation.bounds
            places = (annotation.quadrilateralPoints ?? []).map(\.pointValue)
            let text = type == "FreeText"
            colors = [annotation.color, text ? annotation.fontColor : nil].flatMap { color -> [CGFloat] in
                guard let rgb = color?.usingColorSpace(.sRGB) else { return [-1, -1, -1, -1] }
                return [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
            }
            sizes = [text ? annotation.font?.pointSize ?? 0 : 0, annotation.border?.lineWidth ?? 0] + (annotation.paths ?? []).map { CGFloat($0.elementCount) }
        }

        func isSame(as other: State, within slack: CGFloat) -> Bool {
            func near(_ a: [CGFloat], _ b: [CGFloat], _ slack: CGFloat) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= slack } }
            func sides(_ r: CGRect) -> [CGFloat] { [r.minX, r.minY, r.maxX, r.maxY] }
            return type == other.type && contents == other.contents && author == other.author
                && near(sides(bounds), sides(other.bounds), slack) && near(places.flatMap { [$0.x, $0.y] }, other.places.flatMap { [$0.x, $0.y] }, slack)
                && near(colors, other.colors, 0.02) && near(sizes, other.sizes, 0.1)
        }
    }

    private let marks: [Mark]

    init(_ document: PDFDocument) { marks = Self.marks(of: document) }

    private static func marks(of document: PDFDocument) -> [Mark] {
        (0..<document.pageCount).flatMap { index in
            (document.page(at: index)?.annotations ?? []).filter { !["Popup", "Link", "Widget"].contains($0.type ?? "") }
                .map { Mark(annotation: $0, page: index, state: State($0)) }
        }
    }

    /// Does in `file`, the same paper as another program has left it, what was done in `document` since. An annotation changed
    /// on both sides is kept as both have it, and one removed on one side and changed on the other stays. False, with nothing
    /// done, when the pages are no longer the same.
    func replay(_ document: PDFDocument, in file: PDFDocument) -> Bool {
        let now = Self.marks(of: document)
        let known = Dictionary(uniqueKeysWithValues: marks.map { (ObjectIdentifier($0.annotation), $0) })
        let here = Set(now.map { ObjectIdentifier($0.annotation) })
        /// What was (nil: nothing, it is new) and what is (nil: it was removed).
        var changes: [(old: Mark?, new: Mark?)] = marks.filter { !here.contains(ObjectIdentifier($0.annotation)) }.map { ($0, nil) }
        for mark in now {
            guard let old = known[ObjectIdentifier(mark.annotation)] else { changes.append((nil, mark)); continue }
            if old.page != mark.page || !old.state.isSame(as: mark.state, within: 0.01) { changes.append((old, mark)) }
        }
        func size(_ document: PDFDocument, _ page: Int) -> CGSize { document.page(at: page)?.bounds(for: .mediaBox).size ?? .zero }
        guard document.pageCount == file.pageCount, Set(changes.flatMap { [$0.old?.page, $0.new?.page].compactMap(\.self) }).allSatisfy({ page in
            abs(size(document, page).width - size(file, page).width) < 1 && abs(size(document, page).height - size(file, page).height) < 1
        }) else { return false }

        var theirs = Dictionary(grouping: Self.marks(of: file), by: \.page)
        func take(_ mark: Mark) -> PDFAnnotation? {
            guard let k = theirs[mark.page]?.firstIndex(where: { $0.state.isSame(as: mark.state, within: 1) }) else { return nil }
            return theirs[mark.page]?.remove(at: k).annotation
        }
        func remove(_ annotation: PDFAnnotation) {
            guard let page = annotation.page else { return }
            if let popup = annotation.popup { page.removeAnnotation(popup) }
            page.removeAnnotation(annotation)
        }
        // What nobody touched is not mistaken for something new that looks the same.
        let changed = Set(changes.compactMap { $0.old.map { ObjectIdentifier($0.annotation) } })
        for mark in marks where !changed.contains(ObjectIdentifier(mark.annotation)) { _ = take(mark) }
        for (old, new) in changes {
            if let old, let before = take(old) { remove(before) }
            guard let new, take(new) == nil, let page = file.page(at: new.page) else { continue }
            page.addAnnotation(Self.copy(of: new.annotation))
        }
        return true
    }

    /// The annotation for another document: one that came from a file is not written into any other (nor does `copy()` take
    /// its words along).
    private static func copy(of annotation: PDFAnnotation) -> PDFAnnotation {
        var properties = annotation.annotationKeyValues
        for key in ["/Parent", "/P", "/Popup", "/AP"] { properties[key] = nil }
        let type = PDFAnnotationSubtype(rawValue: "/" + (annotation.type ?? "")), bounds = annotation.bounds
        let copy = switch annotation.type {
        case "Text": NoteAnnotation(bounds: bounds, forType: type, withProperties: properties)
        case "FreeText": TextBoxAnnotation(bounds: bounds, forType: type, withProperties: properties)
        case "Ink": InkAnnotation(bounds: bounds, forType: type, withProperties: properties)
        case "Square": RectangleAnnotation(bounds: bounds, forType: type, withProperties: properties)
        default: PDFAnnotation(bounds: bounds, forType: type, withProperties: properties)
        }
        copy.color = annotation.color
        copy.interiorColor = annotation.interiorColor
        copy.border = annotation.border
        copy.contents = annotation.contents
        copy.userName = annotation.userName
        copy.modificationDate = annotation.modificationDate
        if annotation.type == "FreeText" {
            copy.font = annotation.font
            copy.fontColor = annotation.fontColor
            copy.alignment = annotation.alignment
        }
        if copy.paths?.isEmpty != false { for path in annotation.paths ?? [] { copy.add(path) } }
        return copy
    }
}
