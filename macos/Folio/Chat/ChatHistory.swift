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
    @State private var renaming: String?
    @State private var newTitle = ""
    @State private var deleting: ChatConversationRecord?
    /// Only chats this agent answered in (CHAT-16).
    @State private var agentFilter: String?
    @FocusState private var titleFocused: Bool

    enum Scope: Hashable { case paper, all }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                // The library's chat belongs to no paper: it lists every chat (CHAT-17).
                if !controller.inLibrary {
                    Picker("", selection: $scope) {
                        Text("这篇论文").tag(Scope.paper)
                        Text("全部对话").tag(Scope.all)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.tertiary)
                    TextField("搜索标题和内容", text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.tertiary)
                    }
                    agentMenu
                }
                .font(.system(size: 12.5))
                .padding(.horizontal, 9).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.6)))
            }
            .padding(12)
            Divider()
            if shown.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: query.isEmpty ? "bubble.left.and.bubble.right" : "magnifyingglass")
                        .font(.system(size: 26)).foregroundStyle(.tertiary)
                    Text(query.isEmpty && agentFilter == nil ? (scope == .paper ? "这篇论文还没有对话" : "还没有对话") : "没有找到匹配的对话")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1, pinnedViews: [.sectionHeaders]) {
                        ForEach(sections, id: \.title) { section in
                            Section {
                                ForEach(section.items) { summary in row(summary) }
                            } header: {
                                Text(section.title)
                                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 3)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(.regularMaterial)
                            }
                        }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 8)
                }
            }
        }
        .frame(width: 360, height: 460)
        .onAppear {
            if controller.inLibrary { scope = .all }
            reload()
        }
        .onChange(of: query) { reload() }
        .onChange(of: scope) { reload() }
        .alert("删除这个对话？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("取消", role: .cancel) { deleting = nil }
            Button("删除", role: .destructive) {
                if let deleting { controller.delete(deleting) }
                deleting = nil
                reload()
            }
        } message: {
            Text("对话记录和它的工作文件夹会被删除，无法恢复。")
        }
    }

    /// Today, yesterday, the last seven days, earlier.
    private var sections: [(title: String, items: [ChatConversationSummary])] {
        let calendar = Calendar.current
        let now = Date()
        func title(_ date: Date) -> String {
            if calendar.isDateInToday(date) { return String(localized: "今天") }
            if calendar.isDateInYesterday(date) { return String(localized: "昨天") }
            if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day, days < 7 {
                return String(localized: "过去 7 天")
            }
            return String(localized: "更早")
        }
        var result: [(title: String, items: [ChatConversationSummary])] = []
        for summary in shown.sorted(by: { $0.conversation.dateModified > $1.conversation.dateModified }) {
            let key = title(summary.conversation.dateModified)
            if let index = result.firstIndex(where: { $0.title == key }) { result[index].items.append(summary) } else { result.append((key, [summary])) }
        }
        return result
    }

    private var shown: [ChatConversationSummary] {
        guard let agentFilter else { return all }
        return all.filter { $0.agents.contains(agentFilter) }
    }

    /// Filters by an agent that answered in the listed chats.
    private var agentMenu: some View {
        let present = all.reduce(into: [String]()) { list, summary in
            for agent in summary.agents where !list.contains(agent) { list.append(agent) }
        }.compactMap(LocalAgent.init(rawValue:))
        return Menu {
            Button { agentFilter = nil } label: {
                if agentFilter == nil { Label("全部智能体", systemImage: "checkmark") } else { Text("全部智能体") }
            }
            Divider()
            ForEach(present, id: \.self) { agent in
                Button { agentFilter = agent.rawValue } label: {
                    Label { Text(AgentLook.name(agent)) } icon: {
                        agentFilter == agent.rawValue ? Image(systemName: "checkmark") : AgentLook.menuImage(agent)
                    }
                }
            }
        } label: {
            if let agent = agentFilter.flatMap(LocalAgent.init(rawValue:)) {
                AgentLook.menuImage(agent, size: 14)
            } else {
                Image(systemName: "line.3.horizontal.decrease.circle")
            }
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(agentFilter == nil ? .tertiary : .primary)
        .help("按智能体筛选")
        .disabled(present.count < 2 && agentFilter == nil)
    }

    private func reload() {
        let library = controller.model.library
        switch scope {
        case .paper:
            let list = (try? controller.itemId.map { try library.chatConversations(aboutItem: $0) } ?? library.chatConversations()) ?? []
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
        HistoryRow(summary: summary, current: summary.id == controller.session?.conversation.id, showsPaper: scope == .all,
                   renaming: renaming == summary.id, newTitle: $newTitle, titleFocused: $titleFocused) {
            controller.open(summary.conversation)
            dismiss()
        } rename: {
            newTitle = summary.conversation.title
            renaming = summary.id
            titleFocused = true
        } commit: { save in
            if save { controller.rename(summary.conversation, to: newTitle) }
            renaming = nil
            reload()
        } delete: {
            deleting = summary.conversation
        }
    }
}

/// The logos of the agents that answered in a chat (at most three), overlapping in one tile.
struct AgentStack: View {
    let agents: [LocalAgent]

    var body: some View {
        let shown = Array(agents.prefix(3))
        switch shown.count {
        case 0:
            Image(systemName: "bubble.left").frame(width: 18, height: 18)
        case 1:
            AgentLook.image(shown[0]).resizable().scaledToFit().frame(width: 18, height: 18)
        default:
            let size: CGFloat = shown.count == 2 ? 14 : 12
            let offsets: [CGSize] = shown.count == 2 ? [CGSize(width: -4, height: -4), CGSize(width: 4, height: 4)]
                : [CGSize(width: -5, height: -5), CGSize(width: 5, height: -5), CGSize(width: 0, height: 5)]
            ZStack {
                ForEach(Array(shown.enumerated()), id: \.offset) { index, agent in
                    AgentLook.image(agent).resizable().scaledToFit().frame(width: size, height: size)
                        .offset(offsets[index])
                }
            }
        }
    }
}

/// One chat in the history: the agents' logos, its title, when and (in 全部对话) about which paper; rename and delete
/// appear under the pointer.
private struct HistoryRow: View {
    let summary: ChatConversationSummary
    let current: Bool
    let showsPaper: Bool
    let renaming: Bool
    @Binding var newTitle: String
    var titleFocused: FocusState<Bool>.Binding
    let open: () -> Void
    let rename: () -> Void
    let commit: (Bool) -> Void
    let delete: () -> Void
    @State private var hovering = false

    var body: some View {
        let conversation = summary.conversation
        let papers = summary.context.filter { $0.kind == .item }
        HStack(spacing: 10) {
            AgentStack(agents: summary.agents.compactMap(LocalAgent.init(rawValue:)))
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.5)))
            VStack(alignment: .leading, spacing: 2) {
                if renaming {
                    TextField("名称", text: $newTitle)
                        .textFieldStyle(.roundedBorder)
                        .focused(titleFocused)
                        .onSubmit { commit(true) }
                        .onExitCommand { commit(false) }
                } else {
                    Text(conversation.title.isEmpty ? String(localized: "未命名对话") : conversation.title)
                        .font(.system(size: 13, weight: current ? .semibold : .regular))
                        .lineLimit(1)
                }
                HStack(spacing: 4) {
                    Text(conversation.dateModified, format: .relative(presentation: .named))
                    if let model = conversation.model, !model.isEmpty {
                        Text("·")
                        Text(ModelProviders.shortName(model)).lineLimit(1)
                    }
                    if showsPaper, let first = papers.first {
                        Text("·")
                        Text(papers.count > 1 ? String(localized: "\(first.label) 等 \(papers.count) 篇") : first.label).lineLimit(1)
                    }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if hovering && !renaming {
                Button(action: rename) { Image(systemName: "pencil") }.buttonStyle(.borderless).help("重命名")
                Button(action: delete) { Image(systemName: "trash") }.buttonStyle(.borderless).help("删除")
            } else if current {
                Text("当前").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.15)))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(current ? AnyShapeStyle(Color.accentColor.opacity(0.12)) : hovering ? AnyShapeStyle(.quaternary.opacity(0.7)) : AnyShapeStyle(.clear)))
        .contentShape(Rectangle())
        .onTapGesture { if !renaming { open() } }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("重命名…", action: rename)
            Button("删除…", role: .destructive, action: delete)
        }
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
                    // Right under the floating panel's header, as the notes are: not under the window's toolbar and
                    // tab bar, which are taller and would leave an empty band (the transcript turns off WebKit's own
                    // inset and shade for that band).
                    ChatPanel(controller: chat)
                        .ignoresSafeArea(edges: settings.inspectorFloating ? .top : [])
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
