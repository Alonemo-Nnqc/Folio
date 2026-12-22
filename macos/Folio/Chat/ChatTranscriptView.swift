import FolioAgent
import FolioChat
import SwiftUI
import WebKit

/// The chat's messages (CHAT-13), drawn by the transcript shared with Windows (shared/agent-chat) in a web view.
/// Only messages that changed are sent to it; streamed text is drawn once per frame there.
struct ChatTranscriptView: NSViewRepresentable {
    let messages: [ChatMessage]
    let papers: [ChatPaper]
    /// What the agent is doing while it works, shown where its answer will appear (nil: 正在思考…).
    var status: String? = nil
    /// An answer whose 插入笔记 went nowhere (the user closed the menu asking where): its button is as before. The
    /// number changes with each such answer.
    var notInserted: (serial: Int, messageId: String)? = nil
    /// Changes when the user asks something: the transcript goes to its end, wherever it was read.
    var asked = 0
    /// Library rows and groups dropped on the transcript join the chat (CHAT-18).
    var drop: ChatDrop? = nil
    /// Figures cut out for figure tours (CHAT-20), by the id the transcript asked with.
    var figures: [String: JSONValue] = [:]
    let handle: (JSONValue) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "folio")
        // Script errors before the page's own handler exists reach the log too.
        let boot = "window.addEventListener('error', e => window.webkit.messageHandlers.folio.postMessage({type: 'log', message: String(e.message) + ' ' + (e.filename || '') + ':' + e.lineno}));"
        configuration.userContentController.addUserScript(WKUserScript(source: boot, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.preferences.isElementFullscreenEnabled = false
        let view = TranscriptWebView(frame: .zero, configuration: configuration)
        view.setValue(false, forKey: "drawsBackground")
        view.underPageBackgroundColor = .clear
        // The page starts right under the panel's own header: WebKit would otherwise inset it by the window's toolbar
        // and tab bar (taller than the floating panel's header) and shade that band as content scrolled under it.
        let adjusts = NSSelectorFromString("_setAutomaticallyAdjustsContentInsets:")
        if view.responds(to: adjusts) {
            typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(view.method(for: adjusts), to: Setter.self)(view, adjusts, false)
        }
        if #available(macOS 26, *) { view.obscuredContentInsets = NSEdgeInsets() }
        view.allowsMagnification = false
        view.navigationDelegate = context.coordinator
        #if DEBUG
        view.isInspectable = true
        #endif
        view.setAccessibilityIdentifier("chatTranscript")
        view.chatDrop = drop
        view.registerChatDrops()
        context.coordinator.webView = view
        Coordinator.latest = context.coordinator
        Coordinator.all.add(context.coordinator)
        context.coordinator.handle = handle
        if let page = Bundle.main.url(forResource: "chat-host", withExtension: "html") {
            view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.handle = handle
        (view as? TranscriptWebView)?.chatDrop = drop
        context.coordinator.show(messages, papers: papers)
        context.coordinator.show(status: status)
        context.coordinator.show(figures: figures)
        if context.coordinator.asked != asked {
            if context.coordinator.asked != nil { context.coordinator.run("folio.scrollToBottom()") }
            context.coordinator.asked = asked
        }
        if let notInserted, notInserted.serial != context.coordinator.notInsertedSerial {
            context.coordinator.notInsertedSerial = notInserted.serial
            context.coordinator.run("folio.setInserted(\(JSONValue.string(notInserted.messageId).encoded()), false)")
        }
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "folio")
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var webView: WKWebView?
        var handle: (JSONValue) -> Void = { _ in }
        /// The transcript last created, for preview hooks (-FolioPreviewChatSelect).
        nonisolated(unsafe) static weak var latest: Coordinator?
        /// Every live transcript, for preview hooks that look for a particular one (-FolioPreviewChatEval).
        nonisolated(unsafe) static let all = NSHashTable<Coordinator>.weakObjects()
        private var ready = false
        var notInsertedSerial = 0
        var asked: Int?
        /// What the page was given for each figure: given again when it changes (boxes adjusted by hand).
        private var sentFigures: [String: JSONValue] = [:]
        private var allFigures: [String: JSONValue] = [:]

        func show(figures: [String: JSONValue]) {
            allFigures = figures
            guard ready else { return }
            for (id, value) in figures where sentFigures[id] != value {
                sentFigures[id] = value
                run("folio.setFigure(\(JSONValue.string(id).encoded()), \(value.encoded()))")
            }
        }
        /// What the page shows: message id → its JSON text.
        private var shown: [String: String] = [:]
        private var order: [String] = []
        private var papers: [ChatPaper] = []
        private var pending: ([ChatMessage], [ChatPaper])?

        /// Runs a call of the page; what fails goes to the debug log.
        func run(_ script: String) {
            webView?.evaluateJavaScript(script) { _, error in
                if let error { Self.debug("error " + String(script.prefix(60)) + " → " + error.localizedDescription) }
            }
        }

        /// `-FolioChatDebugLog <file>`: what the transcript did, for tests.
        static func debug(_ line: String) {
            guard let path = UserDefaults.standard.string(forKey: "FolioChatDebugLog") else { return }
            let text = "\(Date().timeIntervalSince1970) \(line)\n"
            if let handle = FileHandle(forWritingAtPath: path) { handle.seekToEndOfFile(); handle.write(Data(text.utf8)); try? handle.close() }
            else { try? text.write(toFile: path, atomically: true, encoding: .utf8) }
        }

        private var shownStatus: String??
        private var wantedStatus: String?

        func show(status: String?) {
            wantedStatus = status
            guard ready, webView != nil, shownStatus != .some(status) else { return }
            shownStatus = .some(status)
            run("folio.setStatus(\(status.map { JSONValue.string($0).encoded() } ?? "null"))")
        }

        /// Each message as the page takes it, kept while the message is unchanged: a long answer with its tools'
        /// output is not encoded again for every streamed word.
        private var encodedCache: [String: (message: ChatMessage, json: String)] = [:]
        private var lastShown = ContinuousClock.now - .seconds(1)
        private var showScheduled = false
        private var wanted: ([ChatMessage], [ChatPaper])?

        /// The transcript as it is now; while an answer streams, the page gets it at most every 60 ms (it shows the
        /// words at its own pace anyway), so that the panel keeps up with the agent.
        func show(_ messages: [ChatMessage], papers: [ChatPaper]) {
            wanted = (messages, papers)
            guard !showScheduled else { return }
            let wait = lastShown + .milliseconds(60) - ContinuousClock.now
            if wait <= .zero { flushShow(); return }
            showScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(wait.components.attoseconds) / 1e18) { [weak self] in
                guard let self else { return }
                self.showScheduled = false
                self.flushShow()
            }
        }

        private func flushShow() {
            guard let (messages, papers) = wanted else { return }
            wanted = nil
            lastShown = .now
            showNow(messages, papers: papers)
        }

        private func encode(_ message: ChatMessage) -> String {
            if let cached = encodedCache[message.id], cached.message == message { return cached.json }
            let json = message.transcriptJSON(errorAction: ChatController.errorAction, look: AgentLook.transcriptLook).encoded()
            encodedCache[message.id] = (message, json)
            return json
        }

        private func showNow(_ messages: [ChatMessage], papers: [ChatPaper]) {
            guard ready, webView != nil else { pending = (messages, papers); return }
            if papers != self.papers {
                self.papers = papers
                let list = JSONValue.array(papers.map { ["label": .string($0.label), "itemId": .string($0.itemId), "title": .string($0.title)] })
                run("folio.setPapers(\(list.encoded()))")
            }
            let encoded = messages.map { ($0.id, encode($0)) }
            if encodedCache.count > messages.count * 2 + 8 { encodedCache = encodedCache.filter { id, _ in messages.contains { $0.id == id } } }
            let ids = encoded.map(\.0)
            // Another chat, or messages removed: draw all again. Otherwise only what changed.
            if order.isEmpty || !ids.starts(with: order) || ids.count < order.count {
                run("folio.setMessages([\(encoded.map(\.1).joined(separator: ","))])")
            } else {
                for (id, json) in encoded where shown[id] != json {
                    run("folio.update(\(json))")
                }
            }
            shown = Dictionary(encoded, uniquingKeysWith: { $1 })
            order = ids
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: body), let value = try? JSONValue.decode(data) else { return }
            if value["type"]?.stringValue == "log" {
                Self.debug("log " + (value["message"]?.stringValue ?? ""))
                return
            }
            if value["type"]?.stringValue == "ready" {
                Self.debug("ready")
                ready = true
                run("folio.setLabels(\(Self.labels.encoded()))")
                shown = [:]
                shownStatus = nil
                sentFigures = [:]
                order = []
                papers = []
                if let (messages, papers) = pending {
                    pending = nil
                    showNow(messages, papers: papers)
                }
                show(status: wantedStatus)
                show(figures: allFigures)
                return
            }
            handle(value)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Self.debug("failed " + error.localizedDescription)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            Self.debug("failed to load " + error.localizedDescription)
        }

        /// Links never navigate the transcript itself.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.navigationType == .other && action.request.url?.isFileURL == true ? .allow : .cancel
        }

        /// The page's words, in Folio's language.
        static var labels: JSONValue {
            [
                "thinking": .string(String(localized: "正在思考…")),
                "thoughtFor": .string(String(localized: "思考了 %@ 秒")),
                "seconds": .string(String(localized: "%@ 秒")),
                "allowOnce": .string(String(localized: "允许一次")),
                "allowForChat": .string(String(localized: "本对话内允许")),
                "reject": .string(String(localized: "拒绝")),
                "allowed": .string(String(localized: "已允许")),
                "rejected": .string(String(localized: "已拒绝")),
                "cancelled": .string(String(localized: "已取消")),
                "wantsTo": .string(String(localized: "智能体想要")),
                "copy": .string(String(localized: "拷贝")),
                "copied": .string(String(localized: "已拷贝")),
                "insertNote": .string(String(localized: "插入笔记")),
                "inserted": .string(String(localized: "已插入笔记")),
                "askAbout": .string(String(localized: "追问")),
                "newMessages": .string(String(localized: "新消息")),
                "added": .string(String(localized: "已添加")),
                "plan": .string(String(localized: "计划")),
                "page": .string(String(localized: "第 %@ 页")),
                "input": .string(String(localized: "输入")),
                "output": .string(String(localized: "输出")),
                "steps": .string(String(localized: "\("%@") 个步骤")),
                "answeredBy": .string(String(localized: "以下由 \("%@") 回答")),
                "figureLoading": .string(String(localized: "正在取出 \("%@")…")),
                "figureOpen": .string(String(localized: "在阅读器中打开这一页")),
                "figureExpand": .string(String(localized: "在画布中展开")),
                "figureWhole": .string(String(localized: "整张图")),
                "figureAdjust": .string(String(localized: "拖动方框或它的四角可调整范围")),
                "figureReset": .string(String(localized: "恢复自动识别的范围")),
                "contents": .string(String(localized: "目录")),
                "stopped": .string(String(localized: "已停止")),
                "stepKinds": [
                    "read": .string(String(localized: "读取 %@ 处")), "search": .string(String(localized: "搜索 %@ 次")),
                    "execute": .string(String(localized: "运行 %@ 条命令")), "edit": .string(String(localized: "修改 %@ 个文件")),
                    "fetch": .string(String(localized: "查看 %@ 个网页")), "other": .string(String(localized: "%@ 个其他步骤")),
                ],
                "errorActions": [
                    "login": .string(String(localized: "在终端中登录")),
                    "settings": .string(String(localized: "打开设置")),
                    "retry": .string(String(localized: "重试")),
                ],
            ]
        }
    }
}

/// The web view never takes the reader's shortcuts or shows its own context menu items for page navigation.
private final class TranscriptWebView: WKWebView, ChatDropForwarding {
    var chatDrop: ChatDrop?

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        chatDragOperation(sender) ?? super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        chatDragOperation(sender) ?? super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        chatDrop?.targeted(false)
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        chatDrop?.accepts(sender.draggingPasteboard) == true || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let chatDrop, chatDrop.accepts(sender.draggingPasteboard) { return chatDrop.perform(sender.draggingPasteboard) }
        return super.performDragOperation(sender)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        // Keep copy and look up; drop reload and navigation.
        menu.items.removeAll { item in
            guard let id = item.identifier?.rawValue else { return false }
            return id.contains("Reload") || id.contains("Back") || id.contains("Forward") || id.contains("OpenLink") || id.contains("DownloadLinked")
        }
        super.willOpenMenu(menu, with: event)
    }
}
