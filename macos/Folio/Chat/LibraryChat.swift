import AppKit
import FolioChat
import FolioCore
import SwiftUI

/// The library window's chat (CHAT-17): the inspector's 对话 tab. It belongs to no paper — it starts empty, offers the
/// selected papers (or the group or tag shown) to add, lists every chat in 历史, opens a cited paper in a reader tab,
/// and puts an answer into the note of the paper it is about (asking which when there are several).
@MainActor
enum LibraryChat {
    private static var shared: ChatController?

    static func controller(for model: AppModel) -> ChatController {
        if let shared { return shared }
        let controller = ChatController(model: model, itemId: nil)
        controller.onCite = { [weak controller] target in
            guard let controller else { return }
            open(target, model: model, papers: controller.session?.papers ?? [])
        }
        controller.onInsertNote = { [weak controller] text in
            guard let controller else { return false }
            return insert(text, model: model, papers: controller.session?.papers ?? [])
        }
        shared = controller
        return controller
    }

    /// 在阅读器中继续: the chat's paper (the first, when it has several) in a reader, with this same chat beside it.
    static func continueInReader(_ controller: ChatController, itemId: String) {
        let model = controller.model
        guard let session = controller.session, let file = model.defaultFile(of: itemId), file.isPDF else {
            model.toasts.show(String(localized: "这篇论文没有 PDF"), systemImage: "doc")
            return
        }
        let conversation = session.conversation
        model.readers.open(fileId: file.id)
        model.readers.reader(for: file.id)?.continueChat(conversation)
    }

    /// A citation opens its paper at the page, in a reader tab.
    static func open(_ target: ChatCitationTarget, model: AppModel, papers: [ChatPaper]) {
        guard let itemId = target.itemId ?? papers.first?.itemId else { return }
        guard let file = model.defaultFile(of: itemId), file.isPDF else {
            model.toasts.show(String(localized: "这篇论文没有 PDF"), systemImage: "doc")
            return
        }
        model.readers.open(fileId: file.id, page: max(target.page - 1, 0), quote: target.quote)
    }

    /// One paper: its note. Several: a menu of their notes, or a new document. None: a new document. False when the
    /// menu was closed without a choice.
    @discardableResult
    static func insert(_ text: String, model: AppModel, papers: [ChatPaper]) -> Bool {
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return false }
        if papers.count == 1 {
            appendToNote(answer, itemId: papers[0].itemId, model: model)
            return true
        }
        if papers.isEmpty {
            newDocument(answer, model: model)
            return true
        }
        let menu = NSMenu()
        let header = NSMenuItem(title: String(localized: "插入到哪里？"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for paper in papers {
            let item = NSMenuItem.closure(String(localized: "\(paper.label) 的笔记 · \(ChatLabels.short(paper.title, 40))")) {
                appendToNote(answer, itemId: paper.itemId, model: model)
            }
            item.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: nil)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let document = NSMenuItem.closure(String(localized: "新建 Markdown 文档")) { newDocument(answer, model: model) }
        document.image = NSImage(systemSymbolName: "doc.badge.plus", accessibilityDescription: nil)
        menu.addItem(document)
        return menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private static func appendToNote(_ answer: String, itemId: String, model: AppModel) {
        if let note = try? model.library.note(for: itemId), note.contains(answer) {
            model.toasts.show(String(localized: "笔记中已有这段回答"), systemImage: "note.text")
            return
        }
        model.appendToNote(itemId: itemId, answer)
        model.toasts.show(String(localized: "已插入笔记"), systemImage: "note.text")
    }

    /// A new Markdown document holding the answer, in the group shown, opened in a tab.
    private static func newDocument(_ answer: String, model: AppModel) {
        model.perform(String(localized: "无法新建 Markdown 文件")) {
            let created = try model.library.createMarkdownDocument(title: String(localized: "对话摘录"), inGroup: model.sidebarSelection.groupId)
            try model.library.writeText(answer + "\n", toFile: created.fileId)
            model.selectedFileIDs = []
            model.selectedItemIDs = [created.itemId]
            DispatchQueue.main.async { model.openMarkdown(fileId: created.fileId, naming: false) }
        }
    }
}

/// The 对话 tab of the library inspector: the chat's title and its history, new chat and more, then the panel.
struct LibraryChatPane: View {
    @Bindable var controller: ChatController

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(controller.session?.isStarted == true ? (controller.session?.conversation.title ?? "") : String(localized: "新对话"))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                ChatHeaderActions(controller: controller)
            }
            .padding(.leading, 16).padding(.trailing, 8).frame(height: 28)
            ChatPanel(controller: controller)
        }
        .onAppear { controller.isVisible = true }
        .onDisappear { controller.isVisible = false }
    }
}
