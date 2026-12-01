import FolioTranslate
import FolioChat
import FolioCore
import SwiftUI

/// 历史 (CHAT-06): this paper's chats first, then every chat, with search; rename and delete from the context menu.
struct ChatHistoryList: View {
    let controller: ChatController
    let dismiss: () -> Void
    @State private var query = ""
    @State private var scope = Scope.paper
    @State private var all: [ChatConversationSummary] = []
    @State private var renaming: ChatConversationRecord?
    @State private var newTitle = ""

    enum Scope: Hashable { case paper, all }

    var body: some View {
        VStack(spacing: 8) {
            Picker("", selection: $scope) {
                Text("本文").tag(Scope.paper)
                Text("全部").tag(Scope.all)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            TextField("搜索对话", text: $query)
                .textFieldStyle(.roundedBorder)
            List {
                if shown.isEmpty {
                    Text(query.isEmpty ? "还没有对话" : "没有找到").foregroundStyle(.secondary)
                }
                ForEach(shown) { summary in
                    Button {
                        controller.open(summary.conversation)
                        dismiss()
                    } label: {
                        row(summary)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("重命名…") { newTitle = summary.conversation.title; renaming = summary.conversation }
                        Button("删除", role: .destructive) { controller.delete(summary.conversation); reload() }
                    }
                }
            }
            .listStyle(.plain)
            .frame(minHeight: 180)
        }
        .padding(10)
        .frame(width: 320, height: 380)
        .onAppear(perform: reload)
        .onChange(of: query) { reload() }
        .onChange(of: scope) { reload() }
        .alert("重命名对话", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名称", text: $newTitle)
            Button("取消", role: .cancel) { renaming = nil }
            Button("存储") {
                if let renaming { controller.rename(renaming, to: newTitle) }
                renaming = nil
                reload()
            }
        }
    }

    private var shown: [ChatConversationSummary] { all }

    private func reload() {
        let library = controller.model.library
        switch scope {
        case .paper:
            let list = (try? library.chatConversations(aboutItem: controller.itemId)) ?? []
            all = query.isEmpty ? list : list.filter { $0.conversation.title.localizedCaseInsensitiveContains(query) }
            if query.count > 1 {
                let ids = Set(((try? library.chatConversations(matching: query)) ?? []).map(\.id))
                all = list.filter { ids.contains($0.id) || $0.conversation.title.localizedCaseInsensitiveContains(query) }
            }
        case .all:
            all = (try? library.chatConversations(matching: query)) ?? []
        }
    }

    private func row(_ summary: ChatConversationSummary) -> some View {
        let conversation = summary.conversation
        let current = conversation.id == controller.session?.conversation.id
        return HStack(alignment: .top, spacing: 8) {
            if let agent = LocalAgent(rawValue: conversation.agent) {
                AgentLook.image(agent).resizable().frame(width: 14, height: 14).padding(.top, 2)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(conversation.title.isEmpty ? String(localized: "未命名对话") : conversation.title)
                    .fontWeight(current ? .semibold : .regular)
                    .lineLimit(2)
                HStack(spacing: 4) {
                    Text(conversation.dateModified, format: .relative(presentation: .named))
                    let papers = summary.context.filter { $0.kind == .item }
                    if scope == .all, let first = papers.first {
                        Text("·")
                        Text(papers.count > 1 ? String(localized: "\(first.label) 等 \(papers.count) 篇") : first.label).lineLimit(1)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

/// Picks papers from the library to add to a chat (CHAT-05).
struct ChatPaperPicker: View {
    let model: AppModel
    let exclude: Set<String>
    let add: ([ChatContextItem]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var chosen: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("添加论文到对话").font(.headline)
            TextField("搜索标题、作者、年份", text: $query)
                .textFieldStyle(.roundedBorder)
            List(results, id: \.id, selection: $chosen) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).lineLimit(2)
                    Text([AuthorFormatter.listDisplay(item.authors), item.year.map(String.init)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.vertical, 2)
            }
            .frame(minHeight: 260)
            HStack {
                Text(chosen.isEmpty ? "" : String(localized: "已选 \(chosen.count) 篇")).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("添加") {
                    add(chosen.compactMap { id in model.snapshot.items[id].map { ChatContextItem(kind: .item, ref: id, label: $0.title) } })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 460, height: 420)
    }

    private var results: [Item] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return model.snapshot.items.values
            .filter { $0.kind == .regular && !$0.isTrashed && !exclude.contains($0.id) }
            .filter { item in
                guard !words.isEmpty else { return true }
                let text = (model.snapshot.searchText[item.id] ?? item.title).lowercased()
                return words.allSatisfy { text.contains($0) }
            }
            .sorted { $0.dateModified > $1.dateModified }
            .prefix(200)
            .map { $0 }
    }
}

/// The reader's right pane: 笔记 | 对话 (CHAT-01).
struct ReaderRightPane: View {
    let model: AppModel
    let notes: ReaderNotesPanel
    let chat: ChatController
    @Bindable var settings: AppSettings
    /// Once shown, the chat stays alive behind the notes, so switching back is instant.
    @State private var chatOpened = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $settings.readerRightTab) {
                Text("笔记").tag("notes")
                Text("对话").tag("chat")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 10)
            .padding(.top, model.settings.inspectorFloating ? 8 : 6)
            .padding(.bottom, 2)
            .accessibilityIdentifier("readerRightTabs")
            ZStack {
                notes.opacity(settings.readerRightTab == "chat" ? 0 : 1)
                    .allowsHitTesting(settings.readerRightTab != "chat")
                if settings.readerRightTab == "chat" || chatOpened {
                    ChatPanel(controller: chat)
                        .opacity(settings.readerRightTab == "chat" ? 1 : 0)
                        .allowsHitTesting(settings.readerRightTab == "chat")
                }
            }
            .animation(.easeOut(duration: 0.15), value: settings.readerRightTab)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: settings.readerRightTab, initial: true) { _, tab in if tab == "chat" { chatOpened = true } }
    }
}
