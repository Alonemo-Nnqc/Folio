import CryptoKit
import Foundation

/// The pictures of notes and documents: in `Images/` beside `Files/`, named after what is in them, so that the same one is
/// kept once and a package never brings two under one name. A note names one as a document in `Files/` would:
/// `![](../Images/image-….png)`, which other programs find too.
extension Library {
    public static let picturesFolder = "Images"
    /// What can be shown on either system.
    public static let pictureTypes: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "avif"]

    /// Keeps a picture; returns its address in a note.
    public func savePicture(_ data: Data, type: String) throws -> String {
        let name = "image-" + SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined() + "." + type.lowercased()
        let folder = store.root.appending(path: Self.picturesFolder, directoryHint: .isDirectory), url = folder.appending(path: name)
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
        return "../\(Self.picturesFolder)/\(name)"
    }

    private static let picture = try! NSRegularExpression(pattern: #"\bImages/(image-[0-9a-f]{12}\.[a-z0-9]{2,5})\b"#)

    /// The pictures kept here that a text names, as paths in the library.
    static func pictures(namedIn text: String) -> Set<String> {
        guard text.contains("Images/image-") else { return [] }
        let source = text as NSString
        return Set(picture.matches(in: text, range: NSRange(location: 0, length: source.length)).map { source.substring(with: $0.range) })
    }
}
