import PDFKit

/// Notes, text boxes and ink that an earlier build saved with an empty appearance ("q Q" in a box of no size): the
/// picture every other reader draws them with, so they showed nowhere but in Folio. Taken off when the file is opened,
/// so that writing the file draws them anew.
enum AppearanceRepair {
    /// How many annotations of `document` had their empty appearance taken off.
    static func repair(_ document: PDFDocument) -> Int {
        var repaired = 0
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let empty = emptyAppearances(on: page)
            guard !empty.isEmpty else { continue }
            for annotation in page.annotations {
                guard let type = annotation.type, ["Ink", "Text", "FreeText", "Square"].contains(type) else { continue }
                // By the upper left corner: PDFKit makes a note it reads 24 points wide and high from there.
                let bounds = annotation.bounds
                guard empty.contains(where: { $0.subtype == type && abs($0.rect.minX - bounds.minX) < 0.5
                    && abs($0.rect.maxY - bounds.maxY) < 0.5 }) else { continue }
                annotation.removeValue(forAnnotationKey: .appearanceDictionary)
                repaired += 1
            }
        }
        return repaired
    }

    /// The kind and rectangle of each note, text box or ink on the page whose normal appearance draws nothing.
    static func emptyAppearances(on page: PDFPage) -> [(subtype: String, rect: CGRect)] {
        guard let dictionary = page.pageRef?.dictionary else { return [] }
        var annots: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dictionary, "Annots", &annots), let annots else { return [] }
        var found: [(String, CGRect)] = []
        for index in 0..<CGPDFArrayGetCount(annots) {
            var entry: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annots, index, &entry), let entry else { continue }
            var name: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(entry, "Subtype", &name), let name else { continue }
            let subtype = String(cString: name)
            guard ["Ink", "Text", "FreeText", "Square"].contains(subtype) else { continue }
            var appearance: CGPDFDictionaryRef?
            var normal: CGPDFStreamRef?
            guard CGPDFDictionaryGetDictionary(entry, "AP", &appearance), let appearance,
                  CGPDFDictionaryGetStream(appearance, "N", &normal), let normal else { continue }
            var format = CGPDFDataFormat.raw
            let data = (CGPDFStreamCopyData(normal, &format) as Data?) ?? Data()
            let content = String(decoding: data, as: UTF8.self).components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            let drawsNothing = content.allSatisfy { $0 == "q" || $0 == "Q" }
            guard drawsNothing, let rect = rectangle(entry) else { continue }
            found.append((subtype, rect))
        }
        return found
    }

    static func rectangle(_ entry: CGPDFDictionaryRef) -> CGRect? {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(entry, "Rect", &array), let array, CGPDFArrayGetCount(array) == 4 else { return nil }
        var v = [CGPDFReal](repeating: 0, count: 4)
        for i in 0..<4 { CGPDFArrayGetNumber(array, i, &v[i]) }
        return CGRect(x: min(v[0], v[2]), y: min(v[1], v[3]), width: abs(v[2] - v[0]), height: abs(v[3] - v[1]))
    }
}
