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
    @State private var source: Source? = .all

    /// Where the list comes from, as in the library's sidebar.
    enum Source: Hashable { case all, unfiled, group(String), tag(String) }

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                sidebar.frame(minWidth: 170, idealWidth: 200, maxWidth: 280)
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索标题、作者、年份", text: $query).textFieldStyle(.plain)
                    }
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.6)))
                    .padding(10)
                    Divider()
                    list
                }
                .frame(minWidth: 380)
            }
            Divider()
            HStack {
                Text(chosen.isEmpty ? String(localized: "勾选要交给智能体阅读的论文") : String(localized: "已选 \(chosen.count) 篇"))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("添加到对话") {
                    add(chosen.compactMap { id in model.snapshot.items[id].map { ChatContextItem(kind: .item, ref: id, label: $0.title) } })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            }
            .padding(12)
        }
        .frame(width: 780, height: 520)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        let snapshot = model.snapshot
        return List(selection: $source) {
            Section("文献库") {
                sourceRow("所有文献", symbol: "books.vertical", count: papers(in: .all).count).tag(Source.all)
                sourceRow("未分组", symbol: "tray", count: papers(in: .unfiled).count).tag(Source.unfiled)
            }
            if !snapshot.topLevelGroups.isEmpty {
                Section("分组") {
                    ForEach(snapshot.groupsInOrder, id: \.group.id) { entry in
                        sourceRow(entry.group.name, symbol: "folder", color: entry.group.colorHex.map { Color(nsColor: NSColor(hex: $0)) },
                                  count: papers(in: .group(entry.group.id)).count)
                            .padding(.leading, CGFloat(entry.depth) * 14)
                            .tag(Source.group(entry.group.id))
                    }
                }
            }
            if !snapshot.tags.isEmpty {
                Section("标签") {
                    ForEach(snapshot.tags) { tag in
                        HStack(spacing: 7) {
                            Circle().fill(Color(nsColor: NSColor(hex: tag.colorHex))).frame(width: 9, height: 9).frame(width: 16)
                            Text(tag.name).lineLimit(1)
                            Spacer(minLength: 4)
                            Text("\(papers(in: .tag(tag.id)).count)").foregroundStyle(.tertiary).monospacedDigit()
                        }
                        .tag(Source.tag(tag.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func sourceRow(_ title: String, symbol: String, color: Color? = nil, count: Int) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).foregroundStyle(color ?? .accentColor).frame(width: 16)
            Text(title).lineLimit(1)
            Spacer(minLength: 4)
            Text("\(count)").foregroundStyle(.tertiary).monospacedDigit()
        }
    }

    // MARK: Papers

    private var list: some View {
        let shown = results
        return Group {
            if shown.isEmpty {
                Text(query.isEmpty ? String(localized: "这里没有论文") : String(localized: "没有找到匹配的论文"))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(shown, id: \.id) { item in
                    paperRow(item)
                }
                .listStyle(.inset)
            }
        }
    }

    private func paperRow(_ item: Item) -> some View {
        let attached = exclude.contains(item.id)
        let on = attached || chosen.contains(item.id)
        let detail = [AuthorFormatter.listDisplay(item.authors), item.year.map(String.init), JournalMetrics.journalName(of: item)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return Button {
            guard !attached else { return }
            if chosen.contains(item.id) { chosen.remove(item.id) } else { chosen.insert(item.id) }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(on ? (attached ? Color.secondary : Color.accentColor) : Color.secondary.opacity(0.6))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).lineLimit(2).font(.system(size: 13, weight: .medium))
                    if !detail.isEmpty { Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1) }
                    if attached { Text("已在对话中").font(.system(size: 11)).foregroundStyle(.tertiary) }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(attached ? 0.6 : 1)
    }

    /// The papers of a source (a group with its subgroups), newest change first.
    private func papers(in source: Source) -> [Item] {
        let snapshot = model.snapshot
        let ids: Set<String>?
        switch source {
        case .all: ids = nil
        case .unfiled: ids = Set(snapshot.items.keys.filter { (snapshot.itemGroups[$0] ?? []).isEmpty })
        case .group(let id):
            var all: Set<String> = []
            var stack = [id]
            while let next = stack.popLast() {
                all.formUnion(snapshot.groupItems[next] ?? [])
                stack += snapshot.childGroups[next] ?? []
            }
            ids = all
        case .tag(let id): ids = snapshot.tagItems[id] ?? []
        }
        return snapshot.items.values
            .filter { !$0.isTrashed && (ids?.contains($0.id) ?? true) }
            .sorted { $0.dateModified > $1.dateModified }
    }

    private var results: [Item] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return papers(in: source ?? .all).filter { item in
            guard !words.isEmpty else { return true }
            let text = (model.snapshot.searchText[item.id] ?? item.title).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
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
    @State private var notesWidth: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                // Behind the chat the notes keep the width they had: resizing the panel then does not lay out the
                // whole note again at every step of the drag.
                notes
                    .frame(width: settings.readerRightTab == "chat" ? notesWidth : nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        if settings.readerRightTab != "chat" || notesWidth == nil { notesWidth = width }
                    }
                    .opacity(settings.readerRightTab == "chat" ? 0 : 1)
                    .allowsHitTesting(settings.readerRightTab != "chat")
                if settings.readerRightTab == "chat" || chatOpened {
                    // Not under the window's tab bar: the floating header is shorter than the toolbar and tab bar it
                    // covers, and the system shades what scrolls in that band (it hid the top of the chat).
                    ChatPanel(controller: chat)
                        .opacity(settings.readerRightTab == "chat" ? 1 : 0)
                        .allowsHitTesting(settings.readerRightTab == "chat")
                }
            }
            .animation(.easeOut(duration: 0.15), value: settings.readerRightTab)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: settings.readerRightTab, initial: true) { _, tab in
            if tab == "chat" { chatOpened = true }
            chat.isVisible = tab == "chat"
        }
    }
}
