import PDFKit

/// Saves a document's annotations with their words and looks intact, and brings back what earlier saves lost.
///
/// On macOS 27 PDFKit writes a string that was set on an annotation and starts with "/" as a PDF name. No reader takes
/// a name for one: a text box's font, size and colour ("/Helvetica 14 Tf 1 0 0 rg") came back as 12 point black, and
/// a note whose text starts with "/" came back empty. What the file had before and nobody changed is written as it was.
enum AnnotationStrings {
    /// A string of an annotation that the file has as a name, and what it said.
    struct Misplaced: Equatable {
        var page: Int
        var subtype: String
        var rect: CGRect
        var key: String
        var text: String
    }

    private static let keys: [(name: String, key: PDFAnnotationKey)] = [
        ("DA", .defaultAppearance), ("Contents", .contents), ("T", .textLabel),
    ]

    // MARK: Saving

    /// Writes `document` to `url`. What PDFKit got wrong is put another way and written once more; annotations that
    /// came out right are left alone, as touching them would replace the look another app gave them.
    /// `password`: what opened the document.
    static func write(_ document: PDFDocument, to url: URL, password: String? = nil) -> Bool {
        guard let options = put(document, to: url, password: password), let written = CGPDFDocument(url as CFURL) else { return false }
        let wrong = written.isUnlocked ? misplaced(in: written) : unseen(in: document)
        guard !wrong.isEmpty else { return true }
        var restore: [(PDFAnnotation, PDFAnnotationKey, String)] = []
        for (annotation, item, key) in matches(wrong, in: document) {
            guard let text = annotation.value(forAnnotationKey: key) as? String, text.hasPrefix("/") else { continue }
            if key == .defaultAppearance {
                annotation.setValue(" " + text, forAnnotationKey: key)
            } else {
                // Invisible in front of the slash; taken out of the file again below.
                annotation.setValue("\u{FEFF}" + text, forAnnotationKey: key)
                restore.append((annotation, key, item.text))
            }
        }
        defer { for (annotation, key, text) in restore { annotation.setValue(text, forAnnotationKey: key) } }
        guard document.write(to: url, withOptions: options) else { return false }
        if !restore.isEmpty { removeMarks(in: url) }
        return true
    }

    /// Writes the document as it is protected, and makes sure it opens again. PDFKit gives some files a new identifier (`/ID`)
    /// without encrypting them anew, though the key is made from it: no password opens what it wrote. Such a file is
    /// encrypted anew here, with the same permissions.
    /// The options that worked; nil: what was written is no use.
    private static func put(_ document: PDFDocument, to url: URL, password: String?) -> [PDFDocumentWriteOption: Any]? {
        func opens() -> Bool {
            guard let written = CGPDFDocument(url as CFURL) else { return false }
            return (written.isUnlocked || written.unlockWithPassword(password ?? "")) && written.numberOfPages == document.pageCount
        }
        if document.write(to: url, withOptions: [:]), opens() { return [:] }
        guard document.isEncrypted else { return nil }
        let options: [PDFDocumentWriteOption: Any] = [.userPasswordOption: password ?? "", .ownerPasswordOption: UUID().uuidString,
                                                      .accessPermissionsOption: NSNumber(value: document.accessPermissions.rawValue)]
        return document.write(to: url, withOptions: options) && opens() ? options : nil
    }

    /// The document is saved with a password, so the file cannot be read back: every string that could go wrong.
    private static func unseen(in document: PDFDocument) -> [Misplaced] {
        (0..<document.pageCount).flatMap { index in
            (document.page(at: index)?.annotations ?? []).flatMap { annotation in
                keys.compactMap { name, key in
                    guard let text = annotation.value(forAnnotationKey: key) as? String, text.hasPrefix("/") else { return nil }
                    // Text boxes keep their own look safe (TextBoxAnnotation); one that came with the file is fine.
                    if key == .defaultAppearance { return nil }
                    return Misplaced(page: index, subtype: annotation.type ?? "", rect: annotation.bounds, key: name, text: text)
                }
            }
        }
    }

    /// Strings written with the mark start with two byte order marks; the first becomes two spaces before the string,
    /// so nothing in the file moves. (In a file with a password they cannot be found, and the mark stays, unseen.)
    private static func removeMarks(in url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), let file = try? FileHandle(forUpdating: url) else { return }
        defer { try? file.close() }
        let marked = Data([0x28, 0xFE, 0xFF, 0xFE, 0xFF])
        let spaces: Set<UInt8> = [0x20, 0x0A, 0x0D]
        var from = data.startIndex
        while let found = data.range(of: marked, in: from..<data.endIndex) {
            from = found.upperBound
            let before = data[max(data.startIndex, found.lowerBound - 12)..<found.lowerBound]
            guard let last = before.last, spaces.contains(last) else { continue }
            let name = String(decoding: before, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.hasSuffix("/Contents") || name.hasSuffix("/T") else { continue }
            try? file.seek(toOffset: UInt64(found.lowerBound - data.startIndex))
            try? file.write(contentsOf: Data([0x20, 0x20, 0x28, 0xFE, 0xFF]))
        }
    }

    // MARK: Opening

    /// Gives annotations back what an earlier save wrote as names. Returns how many were mended.
    static func recover(_ document: PDFDocument) -> Int {
        guard let file = document.documentRef else { return 0 }
        let found = matches(misplaced(in: file), in: document)
        for (annotation, item, key) in found {
            annotation.setValue(key == .defaultAppearance ? " " + item.text : item.text, forAnnotationKey: key)
        }
        return Set(found.map { ObjectIdentifier($0.0) }).count
    }

    // MARK: Reading the file

    /// Every annotation string in the file that is a name.
    static func misplaced(in file: CGPDFDocument) -> [Misplaced] {
        guard file.isUnlocked, file.numberOfPages > 0 else { return [] }
        var found: [Misplaced] = []
        for number in 1...file.numberOfPages {
            var annots: CGPDFArrayRef?
            guard let dictionary = file.page(at: number)?.dictionary,
                  CGPDFDictionaryGetArray(dictionary, "Annots", &annots), let annots else { continue }
            for index in 0..<CGPDFArrayGetCount(annots) {
                var entry: CGPDFDictionaryRef?
                var subtype: UnsafePointer<CChar>?
                guard CGPDFArrayGetDictionary(annots, index, &entry), let entry,
                      CGPDFDictionaryGetName(entry, "Subtype", &subtype), let subtype else { continue }
                for (name, _) in keys {
                    var value: UnsafePointer<CChar>?
                    guard CGPDFDictionaryGetName(entry, name, &value), let value,
                          let rect = AppearanceRepair.rectangle(entry) else { continue }
                    found.append(Misplaced(page: number - 1, subtype: String(cString: subtype), rect: rect, key: name,
                                           text: "/" + decoded(String(cString: value))))
                }
            }
        }
        return found
    }

    /// PDFKit escapes a name's characters twice; the reader of the file undid it once ("#20" is a space).
    static func decoded(_ name: String) -> String {
        let bytes = Array(name.utf8)
        var text: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if bytes[index] == 0x23, index + 2 < bytes.count,
               let byte = UInt8(String(decoding: bytes[index + 1...index + 2], as: UTF8.self), radix: 16) {
                text.append(byte)
                index += 3
            } else {
                text.append(bytes[index])
                index += 1
            }
        }
        return String(decoding: text, as: UTF8.self)
    }

    /// The annotations of `document` that `items` are about.
    private static func matches(_ items: [Misplaced], in document: PDFDocument) -> [(PDFAnnotation, Misplaced, PDFAnnotationKey)] {
        var used: Set<String> = []
        return items.compactMap { item in
            guard let key = keys.first(where: { $0.name == item.key })?.key,
                  let annotation = document.page(at: item.page)?.annotations.first(where: { annotation in
                      // By the upper left corner: PDFKit makes a note it reads 24 points wide and high from there.
                      annotation.type == item.subtype && abs(annotation.bounds.minX - item.rect.minX) < 0.5
                          && abs(annotation.bounds.maxY - item.rect.maxY) < 0.5
                          && !used.contains("\(ObjectIdentifier(annotation)) \(item.key)")
                          // While saving, the one that says the same; while opening, the one that says nothing.
                          && (annotation.value(forAnnotationKey: key) as? String).map { $0.isEmpty || $0 == item.text } ?? true
                  }) else { return nil }
            used.insert("\(ObjectIdentifier(annotation)) \(item.key)")
            return (annotation, item, key)
        }
    }
}
