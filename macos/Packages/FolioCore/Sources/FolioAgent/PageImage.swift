import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The picture in a tool's result (`view_page`): kept small, because a few megabytes of it fill an agent's context window.
enum PageImage {
    /// Where a result carries its picture: `{"mime_type", "data"}` (base64). MCP sends it as an image, the command line saves it.
    static let key = "page_image"
    static let longSide: CGFloat = 1568
    static let maxBytes = 300_000

    static func jpeg(_ image: CGImage) -> Data? {
        var smallest: Data?
        for quality in [0.85, 0.7, 0.55, 0.4] {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            smallest = data as Data
            if data.length <= maxBytes { break }
        }
        return smallest
    }

    /// The result without its picture, and the picture.
    static func split(_ result: JSONValue) -> (rest: JSONValue, mimeType: String, data: String)? {
        guard case .object(var fields) = result, let image = fields.removeValue(forKey: key),
              let data = image["data"]?.stringValue else { return nil }
        return (.object(fields), image["mime_type"]?.stringValue ?? "image/jpeg", data)
    }
}
