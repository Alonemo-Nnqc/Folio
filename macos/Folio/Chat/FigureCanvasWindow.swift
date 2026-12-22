import AppKit
import FolioAgent
import FolioChat
import WebKit

/// A figure tour on a canvas of its own (CHAT-20): a large window with the figure, the camera going from part to part
/// and each part's explanation beside it (figureCanvas.ts in the shared transcript). Citations in it open the paper as
/// the chat's do. One at a time: another figure takes the same window.
@MainActor
final class FigureCanvasWindow: NSObject, WKScriptMessageHandler, NSWindowDelegate {
    private static var current: FigureCanvasWindow?

    private let window: NSWindow
    private let webView: WKWebView
    private var pending: String?
    private var ready = false
    private var handle: (JSONValue) -> Void

    static func show(_ data: JSONValue, index: Int, papers: [ChatPaper], handle: @escaping (JSONValue) -> Void) {
        let canvas = current ?? FigureCanvasWindow(handle: handle)
        current = canvas
        canvas.handle = handle
        let papersJSON: JSONValue = .array(papers.map { ["label": .string($0.label), "itemId": .string($0.itemId), "title": .string($0.title)] })
        let title = [data["spec"]?["figure"]?.stringValue, data["spec"]?["page"]?.intValue.map { String(localized: "第 \($0) 页") }].compactMap { $0 }
        canvas.window.title = title.isEmpty ? String(localized: "框架图导览") : title.joined(separator: " · ")
        canvas.send("folio.showCanvas(\(data.encoded()), \(index), \(ChatTranscriptView.Coordinator.labels.encoded()), \(papersJSON.encoded()))")
        canvas.window.makeKeyAndOrderFront(nil)
    }

    private init(handle: @escaping (JSONValue) -> Void) {
        self.handle = handle
        let configuration = WKWebViewConfiguration()
        webView = WKWebView(frame: .zero, configuration: configuration)
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: (visible.width * 0.82).rounded(), height: (visible.height * 0.85).rounded())
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        configuration.userContentController.add(self, name: "folio")
        webView.setValue(false, forKey: "drawsBackground")
        #if DEBUG
        webView.isInspectable = true
        #endif
        // The app's own appearance: a light stage in Light Mode, a dark one in Dark Mode (the canvas's colours follow).
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 0x35 / 255.0, green: 0x35 / 255.0, blue: 0x35 / 255.0, alpha: 1) : NSColor(srgbRed: 0.949, green: 0.949, blue: 0.957, alpha: 1)
        }
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = webView
        window.center()
        window.setFrameAutosaveName("FolioFigureCanvas")
        window.keepOnScreen()
        if let page = Bundle.main.url(forResource: "chat-host", withExtension: "html"),
           var components = URLComponents(url: page, resolvingAgainstBaseURL: false) {
            components.query = "canvas"
            if let url = components.url { webView.loadFileURL(url, allowingReadAccessTo: page.deletingLastPathComponent()) }
        }
    }

    private func send(_ script: String) {
        if ready { webView.evaluateJavaScript(script) } else { pending = script }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: body),
              let value = try? JSONValue.decode(data) else { return }
        switch value["type"]?.stringValue {
        case "ready":
            ready = true
            if let pending { webView.evaluateJavaScript(pending) }
            pending = nil
        case "figureClose":
            window.close()
        case "cite", "figureBoxes":
            handle(value)
        default:
            break
        }
    }

    func windowWillClose(_ notification: Notification) {
        webView.evaluateJavaScript("folio.closeCanvas && folio.closeCanvas()")
    }
}
