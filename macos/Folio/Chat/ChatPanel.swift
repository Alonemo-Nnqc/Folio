import AppKit
import FolioChat
import FolioCore
import FolioTranslate
import SwiftUI

/// The reader's 对话 tab (CHAT-01…CHAT-11): agent, model and level on top, the transcript, then what goes with the next
/// message (context chips, quoted selections) and the message box.
struct ChatPanel: View {
    @Bindable var controller: ChatController
    @State private var composerHeight: CGFloat = 22
    @State private var showsHistory = false
    @State private var addingPaper = false
    @State private var listIndex = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.6)
            if let session = controller.session {
                content(session)
            } else if controller.hub.installed == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                noAgents
            }
        }
        .onAppear { controller.prepare() }
        .onChange(of: controller.session?.agent, initial: true) { _, agent in if let agent { controller.loadModels(for: agent) } }
        .sheet(isPresented: $addingPaper) {
            ChatPaperPicker(model: controller.model, exclude: Set(controller.session?.context.filter { $0.kind == .item }.map(\.ref) ?? [])) { items in
                controller.add(items)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            if let session = controller.session {
                agentMenu(session)
                if let option = controller.choices(.model) { optionMenu(option, category: .model, help: String(localized: "模型")) }
                if let option = controller.choices(.effort) { optionMenu(option, category: .effort, help: String(localized: "思考强度")) }
            }
            Spacer(minLength: 4)
            Button { showsHistory.toggle() } label: { Image(systemName: "clock") }
                .buttonStyle(.borderless)
                .help("历史对话")
                .accessibilityIdentifier("chatHistory")
                .popover(isPresented: $showsHistory, arrowEdge: .bottom) {
                    ChatHistoryList(controller: controller) { showsHistory = false }
                }
            Button { controller.newChat() } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(.borderless)
                .help("新对话")
                .accessibilityIdentifier("chatNew")
                .disabled(controller.session?.isStarted != true)
            moreMenu
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
    }

    private func agentMenu(_ session: ChatSession) -> some View {
        Menu {
            ForEach(controller.agents, id: \.self) { agent in
                Button { controller.choose(agent: agent) } label: {
                    Label { Text(AgentLook.name(agent)) } icon: { AgentLook.menuImage(agent) }
                }
                .disabled(session.isStarted && agent != session.agent)
            }
            if session.isStarted {
                Divider()
                Text("对话开始后不能更换智能体")
            }
            Divider()
            Button("重新检测智能体") { controller.hub.refreshAgents() }
        } label: {
            HStack(spacing: 5) {
                AgentLook.menuImage(session.agent, size: 15)
                Text(AgentLook.name(session.agent)).lineLimit(1)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("智能体")
        .accessibilityIdentifier("chatAgent")
    }

    private func optionMenu(_ option: ChatConfigOption, category: ChatConfigOption.Category, help: String) -> some View {
        let current = option.choices.first { $0.value == option.current }?.name ?? option.current ?? String(localized: "默认")
        return Menu {
            ForEach(option.choices, id: \.value) { choice in
                Button {
                    controller.choose(category, value: choice.value)
                } label: {
                    if choice.value == option.current { Label(choice.name, systemImage: "checkmark") } else { Text(choice.name) }
                }
                .help(choice.description ?? "")
            }
        } label: {
            Text(category == .effort ? ChatLabels.effort(current) : current).lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help(help)
        .accessibilityIdentifier(category == .model ? "chatModel" : "chatEffort")
        .onAppear { if category == .model, let agent = controller.session?.agent { controller.loadModels(for: agent) } }
    }

    private var moreMenu: some View {
        Menu {
            Button("在终端中继续") { controller.continueInTerminal() }
                .disabled(!controller.canContinueInTerminal)
            Button("在 Finder 中显示工作文件夹") { controller.revealWorkspace() }
                .disabled(controller.session?.isStarted != true)
            Divider()
            Button("对话设置…") { ChatController.openAISettings() }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多")
    }

    // MARK: Body

    @ViewBuilder
    private func content(_ session: ChatSession) -> some View {
        ZStack {
            ChatTranscriptView(messages: session.messages, papers: session.papers) { controller.handle($0) }
                .opacity(session.messages.isEmpty ? 0 : 1)
            if session.messages.isEmpty { emptyState(session) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        if session.isConnecting || !session.status.isEmpty {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(session.isConnecting ? String(localized: "正在启动 \(AgentLook.name(session.agent))…") : session.status)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 12).padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(.opacity)
        }
        bottom(session)
    }

    private func emptyState(_ session: ChatSession) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.context.first { $0.kind == .item }?.label ?? String(localized: "与智能体对话"))
                        .font(.headline)
                        .lineLimit(3)
                    Text("回答会标注页码，点击即可跳到原文")
                        .font(.callout).foregroundStyle(.secondary)
                }
                let actions = ReadingSkills.actions(paperCount: session.context.filter { $0.kind == .item }.count)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                    ForEach(actions) { skill in
                        Button { controller.run(skill) } label: {
                            Label(ChatLabels.action(skill), systemImage: ChatLabels.symbol(skill))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 7).padding(.horizontal, 10)
                                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("chatAction-\(skill.id)")
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func bottom(_ session: ChatSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            contextRow(session)
            ForEach(Array(controller.quotes.enumerated()), id: \.offset) { index, quote in
                HStack(alignment: .top, spacing: 6) {
                    Rectangle().fill(Color.accentColor).frame(width: 2.5).clipShape(Capsule())
                    VStack(alignment: .leading, spacing: 1) {
                        Text(quote.ref).lineLimit(3).font(.callout).foregroundStyle(.secondary)
                        if let page = quote.page { Text("第 \(page) 页").font(.caption2).foregroundStyle(.tertiary) }
                    }
                    Spacer(minLength: 0)
                    Button { controller.quotes.remove(at: index) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(.tertiary).help("移除")
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let list = popupList(session), !list.isEmpty {
                popup(list)
            }
            HStack(alignment: .bottom, spacing: 6) {
                ChatComposer(text: $controller.draft, height: $composerHeight,
                             placeholder: session.isStarted ? String(localized: "继续提问…") : String(localized: "问问这篇论文…  / 快捷动作  @ 添加论文"),
                             focusRequest: controller.focusRequest,
                             onReturn: { submit(session) },
                             onArrow: { up in moveInList(session, up: up) },
                             onEscape: { dismissList() })
                    .frame(height: composerHeight)
                sendButton(session)
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .textBackgroundColor).opacity(0.7)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
        }
        .padding(.horizontal, 10).padding(.bottom, 10).padding(.top, 4)
    }

    private func sendButton(_ session: ChatSession) -> some View {
        Group {
            if session.isRunning {
                Button { controller.stop() } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 20))
                }
                .help("停止 (Esc)")
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("chatStop")
            } else {
                Button { controller.send() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 20))
                }
                .help("发送 (↩)")
                .disabled(controller.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && controller.quotes.isEmpty)
                .accessibilityIdentifier("chatSend")
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Color.accentColor)
        .padding(.bottom, 1)
    }

    // MARK: Context chips

    private func contextRow(_ session: ChatSession) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(session.context.filter { $0.kind != .selection }) { item in
                    HStack(spacing: 3) {
                        Image(systemName: ChatLabels.symbol(item.kind)).font(.caption2)
                        Text(item.label).lineLimit(1).frame(maxWidth: 160, alignment: .leading)
                        if !session.isStarted {
                            Button { controller.remove(item) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                                .buttonStyle(.borderless)
                                .help("不带这项上下文")
                                .accessibilityLabel("移除 \(item.label)")
                        }
                    }
                    .font(.caption)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(.quaternary.opacity(0.7)))
                    .help(item.label)
                }
                addMenu(session)
            }
        }
        .frame(height: 22)
    }

    private func addMenu(_ session: ChatSession) -> some View {
        Menu {
            Button("文献库中的论文…") { addingPaper = true }
            if let paper = controller.paperItem(controller.itemId), !session.context.contains(where: { $0.kind == .item && $0.ref == controller.itemId }) {
                Button("当前论文") { controller.add([paper]) }
            }
            Divider()
            Button("本地文件…") { chooseFiles() }
            Button("网页链接…") { askForLink() }
        } label: {
            Image(systemName: "plus").font(.caption.weight(.semibold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("添加论文或资料")
        .accessibilityIdentifier("chatAddContext")
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = String(localized: "选择要交给智能体阅读的文件")
        guard panel.runModal() == .OK else { return }
        controller.add(panel.urls.map { ChatContextItem(kind: .file, ref: $0.path, label: $0.lastPathComponent) })
    }

    private func askForLink() {
        let alert = NSAlert()
        alert.messageText = String(localized: "添加网页链接")
        alert.informativeText = String(localized: "智能体会在需要时打开这个网页。")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "https://"
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "添加"))
        alert.addButton(withTitle: String(localized: "取消"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        controller.add([ChatContextItem(kind: .url, ref: url.absoluteString, label: url.host() ?? url.absoluteString)])
    }

    // MARK: "/" and "@" lists

    private enum ListEntry: Identifiable {
        case action(ReadingSkills.Skill)
        case command(ChatCommand)
        case paper(Item)

        var id: String {
            switch self {
            case .action(let skill): "a:" + skill.id
            case .command(let command): "c:" + command.name
            case .paper(let item): "p:" + item.id
            }
        }
    }

    /// What the draft asks for: "/…" lists quick actions and the agent's commands, a trailing "@…" lists papers.
    private func popupList(_ session: ChatSession) -> [ListEntry]? {
        let draft = controller.draft
        if draft.hasPrefix("/"), !draft.contains(" "), !draft.contains("\n") {
            let query = String(draft.dropFirst()).lowercased()
            let actions = ReadingSkills.actions(paperCount: session.context.filter { $0.kind == .item }.count)
                .filter { query.isEmpty || ChatLabels.action($0).lowercased().contains(query) || $0.id.contains(query) }
                .map(ListEntry.action)
            let commands = session.commands.filter { query.isEmpty || $0.name.lowercased().hasPrefix(query) }.prefix(30).map(ListEntry.command)
            return actions + commands
        }
        if let range = draft.range(of: #"@([^\s@]*)$"#, options: .regularExpression) {
            let query = draft[range].dropFirst().lowercased()
            let items = controller.model.snapshot.items.values
                .filter { $0.kind == .regular && !$0.isTrashed && (query.isEmpty || $0.title.lowercased().contains(query)) }
                .sorted { $0.dateModified > $1.dateModified }
                .prefix(8)
            return items.map(ListEntry.paper)
        }
        return nil
    }

    private func popup(_ list: [ListEntry]) -> some View {
        let selected = min(listIndex, list.count - 1)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, entry in
                        Button { pick(entry) } label: {
                            HStack(spacing: 8) {
                                switch entry {
                                case .action(let skill):
                                    Image(systemName: ChatLabels.symbol(skill)).frame(width: 16)
                                    Text(ChatLabels.action(skill))
                                case .command(let command):
                                    Image(systemName: "command").frame(width: 16)
                                    Text("/" + command.name).font(.callout.monospaced())
                                    Text(command.description).foregroundStyle(.secondary).lineLimit(1)
                                case .paper(let item):
                                    Image(systemName: "doc.text").frame(width: 16)
                                    Text(item.title).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 6).fill(index == selected ? Color.accentColor.opacity(0.18) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(entry.id)
                    }
                }
                .padding(4)
            }
            .frame(maxHeight: 200)
            .fixedSize(horizontal: false, vertical: true)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.separator))
            .onChange(of: selected) { _, index in proxy.scrollTo(list[index].id) }
        }
    }

    private func pick(_ entry: ListEntry) {
        listIndex = 0
        switch entry {
        case .action(let skill):
            controller.draft = ""
            controller.run(skill)
        case .command(let command):
            controller.draft = "/" + command.name + " "
        case .paper(let item):
            if let range = controller.draft.range(of: #"@([^\s@]*)$"#, options: .regularExpression) { controller.draft.removeSubrange(range) }
            controller.add([ChatContextItem(kind: .item, ref: item.id, label: item.title)])
        }
        controller.focusComposer()
    }

    private func submit(_ session: ChatSession) -> Bool {
        if let list = popupList(session), !list.isEmpty {
            pick(list[min(listIndex, list.count - 1)])
            return true
        }
        guard !session.isRunning else { return true }
        controller.send()
        return true
    }

    private func moveInList(_ session: ChatSession, up: Bool) -> Bool {
        guard let list = popupList(session), !list.isEmpty else { return false }
        listIndex = up ? max(0, min(listIndex, list.count - 1) - 1) : min(list.count - 1, listIndex + 1)
        return true
    }

    private func dismissList() -> Bool {
        guard controller.draft.hasPrefix("/") || controller.draft.range(of: #"@([^\s@]*)$"#, options: .regularExpression) != nil else {
            if controller.session?.isRunning == true { controller.stop(); return true }
            return false
        }
        controller.draft = ""
        return true
    }

    private var noAgents: some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(.secondary)
            Text("这台 Mac 上没有找到智能体").font(.headline)
            Text("安装 Claude Code、Codex、Gemini CLI 等任一命令行智能体并登录后，即可在这里与它讨论论文。")
                .multilineTextAlignment(.center).font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("重新检测") { controller.hub.refreshAgents() }
                Button("AI 设置…") { ChatController.openAISettings() }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Names, icons and words the panel shows for agents, actions and context.
enum AgentLook {
    static func name(_ agent: LocalAgent) -> String {
        TranslationServiceCatalog.service(id: agent.serviceID)?.displayName ?? agent.command
    }

    static func image(_ agent: LocalAgent) -> Image {
        if NSImage(named: "service-\(agent.serviceID)") != nil { return Image("service-\(agent.serviceID)") }
        return Image(systemName: "terminal")
    }

    /// The icon drawn at `size`: menus on macOS show a label's image at its own size, ignoring SwiftUI's frame.
    static func menuImage(_ agent: LocalAgent, size: CGFloat = 16) -> Image {
        guard let source = NSImage(named: "service-\(agent.serviceID)") else { return Image(systemName: "terminal") }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            source.draw(in: rect)
            return true
        }
        return Image(nsImage: image)
    }
}

enum ChatLabels {
    static func action(_ skill: ReadingSkills.Skill) -> String {
        guard let action = skill.action else { return skill.id }
        return String(localized: String.LocalizationValue(action))
    }

    static func symbol(_ skill: ReadingSkills.Skill) -> String {
        switch skill.id {
        case "explain-paper": "book.pages"
        case "figure-table": "chart.bar.xaxis"
        case "math-derivation": "function"
        case "critical-review": "checklist"
        case "compare-papers": "rectangle.split.2x1"
        case "glossary": "character.book.closed"
        case "reading-notes": "note.text"
        default: "sparkles"
        }
    }

    static func symbol(_ kind: ChatContextItem.Kind) -> String {
        switch kind {
        case .item: "doc.text"
        case .group: "folder"
        case .tag: "tag"
        case .annotations: "highlighter"
        case .note: "note.text"
        case .selection: "text.quote"
        case .file: "doc"
        case .url: "link"
        }
    }

    /// Thinking levels in Folio's words where it has them.
    static func effort(_ level: String) -> String {
        switch level.lowercased() {
        case "off", "none": String(localized: "不思考")
        case "minimal": String(localized: "极低")
        case "low": String(localized: "低")
        case "medium": String(localized: "中")
        case "high": String(localized: "高")
        case "xhigh": String(localized: "很高")
        case "max": String(localized: "最高")
        default: level
        }
    }
}
