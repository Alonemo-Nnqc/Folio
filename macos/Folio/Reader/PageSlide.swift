import AppKit
import PDFKit

/// Keeps the reading position of a PDF view while its width changes frame by frame.
final class PageSlide: NSObject {
    private weak var view: PDFView?
    private let page: PDFPage
    private let point: NSPoint

    /// Just under the toolbar, in the middle: what is read there stays there.
    private static func anchor(in view: PDFView) -> NSPoint {
        let inset = view.documentView?.enclosingScrollView?.contentInsets.top ?? 0
        return NSPoint(x: view.bounds.midX, y: view.isFlipped ? view.bounds.minY + inset + 1 : view.bounds.maxY - inset - 1)
    }

    init?(_ view: PDFView) {
        let anchor = Self.anchor(in: view)
        guard let page = view.page(for: anchor, nearest: true) else { return nil }
        self.view = view
        self.page = page
        point = view.convert(anchor, to: page)
        super.init()
        view.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(follow), name: NSView.frameDidChangeNotification, object: view)
    }

    var place: (page: PDFPage, y: CGFloat) { (page, point.y) }

    @objc private func follow() {
        guard let view, let clip = view.documentView?.enclosingScrollView?.contentView else { return }
        view.layoutDocumentView()
        let wanted = clip.convert(Self.anchor(in: view), from: view), now = clip.convert(view.convert(point, from: page), from: view)
        guard abs(now.y - wanted.y) > 0.25 else { return }
        var bounds = clip.bounds
        bounds.origin.y += now.y - wanted.y
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    func finish() {
        follow()
        NotificationCenter.default.removeObserver(self)
    }
}
