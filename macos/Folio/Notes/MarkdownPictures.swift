import AppKit
import FolioCore
import ImageIO
import UniformTypeIdentifiers

extension NSAttributedString.Key {
    /// On the first character of a line that is a picture: a `MarkdownPictureRun`.
    static let mdPicture = NSAttributedString.Key("FolioMarkdownPicture")
}

extension Notification.Name {
    /// A picture came in, or its size became known (object: its address in the text).
    static let folioMarkdownPictureDidChange = Notification.Name("FolioMarkdownPictureDidChange")
}

/// A picture on a line of its own, as it is drawn: itself, or what stands for it.
final class MarkdownPictureRun: NSObject {
    enum Look: Equatable {
        case picture(key: String)
        /// It is on the network, and comes when it is asked for.
        case button(String)
        case note(String)
    }
    let target: String
    let look: Look
    let size: CGSize
    let x: CGFloat
    /// Under the line's own text (while it is being written), not in its place.
    let isBelow: Bool

    init(target: String, look: Look, size: CGSize, x: CGFloat, isBelow: Bool) {
        self.target = target; self.look = look; self.size = size; self.x = x; self.isBelow = isBelow
    }
}

/// The pictures of notes and documents. How large one is is read at once (from the start of its file), the picture itself
/// beside; those on the network only when they are wanted: showing one tells its server that the note was read (an agent
/// may have written the address).
enum MarkdownPictures {
    static let tallest: CGFloat = 720
    static let gap: CGFloat = 6

    /// Addresses in the text are as seen from here, like those of the documents in it.
    static var folder: URL { AppDelegate.shared.model.library.root.appending(path: "Files", directoryHint: .isDirectory) }

    private static let pictures: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 200 << 20
        return cache
    }()
    private static var sizes: [String: CGSize?] = [:]
    /// What was asked for from the network and came.
    private static var fetched: [String: Data] = [:]
    private static var failed: Set<String> = []
    private static var coming: Set<String> = []

    static func isRemote(_ target: String) -> Bool { target.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil }

    /// Where a picture that is not on the network is.
    static func url(_ target: String, base: URL? = nil) -> URL? {
        if target.lowercased().hasPrefix("data:image/") { return URL(string: target) }
        if target.lowercased().hasPrefix("file://") { return URL(string: target) }
        guard target.range(of: "^[A-Za-z][A-Za-z0-9+.-]+:", options: .regularExpression) == nil else { return nil }
        let path = String(target.replacingOccurrences(of: "\\", with: "/").prefix { $0 != "?" && $0 != "#" })
        return URL(fileURLWithPath: path.removingPercentEncoding ?? path, relativeTo: base ?? folder).standardizedFileURL
    }

    /// What identifies a picture as it is now: a file that is written anew is another.
    private static func key(_ target: String) -> String? {
        if isRemote(target) { return target }
        guard let url = url(target) else { return nil }
        guard url.isFileURL else { return target }
        guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
        return "\(date.timeIntervalSinceReferenceDate)|\(url.path)"
    }

    static func run(_ picture: MarkdownPicture, width: CGFloat, x: CGFloat, isBelow: Bool, fontSize: CGFloat) -> MarkdownPictureRun {
        func said(_ look: MarkdownPictureRun.Look, _ text: String) -> MarkdownPictureRun {
            let font = noteFont(fontSize), wanted = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 24
            return MarkdownPictureRun(target: picture.target, look: look, size: CGSize(width: min(wanted, max(width, 40)), height: ceil(MarkdownStyler.lineHeight(font)) + 12), x: x, isBelow: isBelow)
        }
        let name = picture.words.isEmpty ? (picture.target.hasPrefix("data:") ? "" : (picture.target as NSString).lastPathComponent.removingPercentEncoding ?? picture.target) : picture.words
        let broken = String(localized: "无法显示图片：\(name)")
        if isRemote(picture.target), fetched[picture.target] == nil {
            let loading = String(localized: "正在载入图片…")
            if coming.contains(picture.target) { return said(.note(loading), loading) }
            if failed.contains(picture.target) { return said(.note(broken), broken) }
            let offer = String(localized: "显示来自 \(URL(string: picture.target)?.host() ?? picture.target) 的图片")
            return said(.button(offer), offer)
        }
        guard let key = key(picture.target), var size = size(of: picture.target, key: key) else { return said(.note(broken), broken) }
        if let own = picture.width { size = CGSize(width: own, height: size.height * own / size.width) }
        let scale = min(1, max(width, 40) / size.width, tallest / size.height)
        return MarkdownPictureRun(target: picture.target, look: .picture(key: key), size: CGSize(width: round(size.width * scale), height: round(size.height * scale)), x: x, isBelow: isBelow)
    }

    static func noteFont(_ fontSize: CGFloat) -> NSFont { .systemFont(ofSize: max(round(fontSize * 0.85), 11)) }

    private static func size(of target: String, key: String) -> CGSize? {
        if let known = sizes[key] { return known }
        let size = measured(target)
        sizes[key] = size
        return size
    }

    /// Its size in points: a picture of a screen says that it has two pixels for each.
    private static func measured(_ target: String) -> CGSize? {
        guard let source = source(target) else { return nil }
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? CGFloat, let height = properties[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0 {
            let dots = properties[kCGImagePropertyDPIWidth] as? CGFloat ?? 72, scale = dots >= 100 ? 72 / dots : 1
            let turned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) > 4
            return CGSize(width: (turned ? height : width) * scale, height: (turned ? width : height) * scale)
        }
        // A drawing (SVG).
        guard let data = data(target), let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        return image.size
    }

    private static func data(_ target: String) -> Data? {
        if let data = fetched[target] { return data }
        return url(target).flatMap { try? Data(contentsOf: $0) }
    }

    private static func source(_ target: String) -> CGImageSource? {
        if let url = url(target), url.isFileURL { return CGImageSourceCreateWithURL(url as CFURL, nil) }
        return data(target).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
    }

    /// The picture, when it is here; otherwise it is read and `folioMarkdownPictureDidChange` follows.
    static func image(_ target: String, key: String) -> NSImage? {
        if let known = pictures.object(forKey: key as NSString) { return known }
        guard !coming.contains(key), !failed.contains(key) else { return nil }
        coming.insert(key)
        let file = url(target).flatMap { $0.isFileURL ? $0 : nil }, data = file == nil ? data(target) : nil
        Task {
            let image = await Task.detached(priority: .userInitiated) { read(file, data) }.value
            coming.remove(key)
            if let image { pictures.setObject(image.value, forKey: key as NSString, cost: Int(image.value.size.width * image.value.size.height) * 4) } else { failed.insert(key) }
            NotificationCenter.default.post(name: .folioMarkdownPictureDidChange, object: target)
        }
        return nil
    }

    private struct Read: @unchecked Sendable { let value: NSImage }

    nonisolated private static func read(_ file: URL?, _ data: Data?) -> Read? {
        let source = file.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) } ?? data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
        // As large as it is ever shown on a screen with two pixels for a point.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 2800, kCGImageSourceShouldCacheImmediately: true]
        if let source, CGImageSourceGetCount(source) > 0, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return Read(value: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)))
        }
        return (data ?? file.flatMap { try? Data(contentsOf: $0) }).flatMap(NSImage.init(data:)).map(Read.init)
    }

    /// Asked for with a click.
    static func fetch(_ target: String) {
        guard isRemote(target), let url = URL(string: target), !coming.contains(target), fetched[target] == nil else { return }
        coming.insert(target)
        failed.remove(target)
        NotificationCenter.default.post(name: .folioMarkdownPictureDidChange, object: target)
        Task {
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.httpShouldHandleCookies = false
            let answer = try? await URLSession(configuration: .ephemeral).data(for: request)
            coming.remove(target)
            if let (data, response) = answer, (response as? HTTPURLResponse)?.statusCode == 200, data.count < 40 << 20 { fetched[target] = data } else { failed.insert(target) }
            NotificationCenter.default.post(name: .folioMarkdownPictureDidChange, object: target)
        }
    }

    // MARK: Drawing

    static func draw(_ run: MarkdownPictureRun, in rect: CGRect, fontSize: CGFloat, isHovered: Bool) {
        switch run.look {
        case .picture(let key):
            let shape = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            guard let image = image(run.target, key: key) else {
                NSColor.labelColor.withAlphaComponent(0.05).setFill()
                shape.fill()
                return
            }
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
            NSGraphicsContext.restoreGraphicsState()
        case .button(let text), .note(let text):
            let isButton = if case .button = run.look { true } else { false }
            let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            if isHovered, isButton { NSColor.labelColor.withAlphaComponent(0.06).setFill(); shape.fill() }
            NSColor.separatorColor.setStroke()
            shape.stroke()
            let font = noteFont(fontSize), style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle
            let height = MarkdownStyler.lineHeight(font)
            (text as NSString).draw(in: CGRect(x: rect.minX + 12, y: rect.midY - height / 2, width: rect.width - 20, height: height),
                                    withAttributes: [.font: font, .foregroundColor: isButton ? NSColor.linkColor : .secondaryLabelColor, .paragraphStyle: style])
        }
    }

    // MARK: Keeping

    /// What a pasteboard holds as a picture: its data and what kind it is. nil when there is text too (Excel and Word bring
    /// a picture of what is copied along).
    static func taken(from pasteboard: NSPasteboard) -> [(data: Data, type: String)] {
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty { return files.compactMap(taken(from:)) }
        guard pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true else { return [] }
        for (type, name) in [(NSPasteboard.PasteboardType.png, "png"), (.init("public.jpeg"), "jpg"), (.init("com.compuserve.gif"), "gif")] {
            if let data = pasteboard.data(forType: type) { return [(data, name)] }
        }
        return pasteboard.data(forType: .tiff).flatMap(png).map { [($0, "png")] } ?? []
    }

    /// A picture file; one of a kind that cannot be shown everywhere becomes a PNG.
    static func taken(from file: URL) -> (data: Data, type: String)? {
        guard let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image), let data = try? Data(contentsOf: file) else { return nil }
        let name = file.pathExtension.lowercased()
        return Library.pictureTypes.contains(name) ? (data, name) : png(data).map { ($0, "png") }
    }

    private static func png(_ data: Data) -> Data? { NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) }
}
