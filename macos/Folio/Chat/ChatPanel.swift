import AppKit
import FolioChat
import FolioCore
import FolioTranslate
import SwiftUI

/// The reader's 对话 tab (CHAT-01…CHAT-11): the transcript, then the message box with what goes with the next message
/// (papers, quoted selections) and the agent, model and thinking level under it. History, new chat and more are in the
/// toolbar row over the panel (ChatHeaderActions).
struct ChatPanel: View {
    @Bindable var controller: ChatController
    @State private var composerHeight: CGFloat = 40
    @State private var addingPaper = false
    @State private var listIndex = 0

    var body: some View {
        VStack(spacing: 0) {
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

    // MARK: Pickers (under the message box)

    private func agentMenu(_ session: ChatSession) -> some View {
        Menu {
            if session.isStarted {
                Text("对话开始后不能更换智能体")
                Divider()
            }
            Picker("智能体", selection: Binding(get: { session.agent }, set: { controller.choose(agent: $0) })) {
                ForEach(controller.agents, id: \.self) { agent in
                    Label { Text(AgentLook.name(agent)) } icon: { AgentLook.menuImage(agent) }.tag(agent)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .disabled(session.isStarted)
            Divider()
            Button("重新检测智能体") { controller.hub.refreshAgents() }
        } label: {
            PillLabel(image: AgentLook.menuImage(session.agent, size: 14), text: AgentLook.name(session.agent), busy: session.isConnecting && !session.isRunning)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("智能体")
        .accessibilityIdentifier("chatAgent")
    }

    @ViewBuilder
    private func modelMenu(_ session: ChatSession) -> some View {
        if let option = controller.choices(.model) {
            let current = option.current ?? ""
            let shown = option.choices.first { $0.value == current }?.name ?? (current.isEmpty ? String(localized: "默认模型") : current)
            let groups = ModelGroup.make(option.choices)
            Menu {
                let binding = Binding(get: { option.current ?? "" }, set: { controller.choose(.model, value: $0) })
                if groups.count > 1, option.choices.count > 14 {
                    // Many models (pi, opencode): one submenu per provider.
                    ForEach(groups) { group in
                        Menu {
                            Picker(group.name, selection: binding) { modelItems(group) }.pickerStyle(.inline).labelsHidden()
                        } label: {
                            Label { Text(group.name) } icon: { ProviderLook.menuImage(group.icon) }
                        }
                    }
                } else {
                    ForEach(groups) { group in
                        Picker(group.name, selection: binding) { modelItems(group) }.pickerStyle(.inline)
                    }
                }
            } label: {
                PillLabel(image: ProviderLook.menuImage(ModelProviders.provider(of: current)?.icon, size: 14), text: ChatLabels.short(ModelProviders.shortName(shown), 22))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(String(localized: "模型：\(current.isEmpty ? String(localized: "默认") : current)"))
            .accessibilityIdentifier("chatModel")
        } else if session.isConnecting || controller.loadingModels.contains(session.agent) {
            PillLabel(image: nil, text: String(localized: "正在读取模型…"), busy: true).foregroundStyle(.secondary)
                .help("正在向智能体读取可用的模型")
        } else {
            // The agent lists no models: it uses the one set in its own configuration.
            PillLabel(image: Image(systemName: "cpu"), text: String(localized: "默认模型")).foregroundStyle(.secondary)
                .help("这个智能体没有提供模型列表，使用它自己配置中的模型")
        }
    }

    @ViewBuilder
    private func modelItems(_ group: ModelGroup) -> some View {
        ForEach(group.choices, id: \.value) { choice in
            Label { Text(ModelProviders.shortName(choice.name)) } icon: { ProviderLook.menuImage(group.icon) }
                .tag(choice.value)
                .help(choice.description ?? choice.value)
        }
    }

    @ViewBuilder
    private func effortMenu(_ session: ChatSession) -> some View {
        if let option = controller.choices(.effort) {
            let current = option.current ?? ""
            Menu {
                Picker("思考强度", selection: Binding(get: { option.current ?? "" }, set: { controller.choose(.effort, value: $0) })) {
                    ForEach(option.choices, id: \.value) { choice in Text(ChatLabels.effort(choice.name)).tag(choice.value) }
                }
                .pickerStyle(.inline)
            } label: {
                PillLabel(image: Image(systemName: "brain"), text: current.isEmpty ? String(localized: "默认") : ChatLabels.effort(current))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("思考强度")
            .accessibilityIdentifier("chatEffort")
        }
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
        statusLine(session)
        bottom(session)
    }

    @ViewBuilder
    private func statusLine(_ session: ChatSession) -> some View {
        if session.isRunning, session.isConnecting || !session.status.isEmpty {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(session.isConnecting ? String(localized: "正在启动 \(AgentLook.name(session.agent))…") : session.status)
                    .lineLimit(1)
            }
            .font(.system(size: 11.5)).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if !session.isRunning, !session.status.isEmpty {
            Label(session.status, systemImage: "exclamationmark.circle")
                .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                .padding(.horizontal, 16).padding(.bottom, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func emptyState(_ session: ChatSession) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center, spacing: 10) {
                    AgentLook.image(session.agent)
                        .resizable().scaledToFit()
                        .frame(width: 22, height: 22)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.quaternary.opacity(0.6)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("与 \(AgentLook.name(session.agent)) 讨论这篇论文").font(.system(size: 14, weight: .semibold))
                        Text("回答会标注页码，点击即可跳到原文").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("快捷动作").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.leading, 8).padding(.bottom, 2)
                    ForEach(ReadingSkills.actions(paperCount: session.context.filter { $0.kind == .item }.count)) { skill in
                        ChatActionRow(skill: skill) { controller.run(skill) }
                    }
                }
            }
            .padding(.horizontal, 14).padding(.top, 18).padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func bottom(_ session: ChatSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let list = popupList(session), !list.isEmpty {
                popup(list)
            }
            VStack(alignment: .leading, spacing: 4) {
                contextRow(session)
                ForEach(Array(controller.quotes.enumerated()), id: \.offset) { index, quote in
                    HStack(alignment: .top, spacing: 6) {
                        Rectangle().fill(Color.accentColor).frame(width: 2.5).clipShape(Capsule())
                        VStack(alignment: .leading, spacing: 1) {
                            Text(quote.ref).lineLimit(3).font(.system(size: 12)).foregroundStyle(.secondary)
                            if let page = quote.page { Text("第 \(page) 页").font(.system(size: 10.5)).foregroundStyle(.tertiary) }
                        }
                        Spacer(minLength: 0)
                        Button { controller.quotes.remove(at: index) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).foregroundStyle(.tertiary).help("移除")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                }
                ChatComposer(text: $controller.draft, height: $composerHeight,
                             placeholder: session.isStarted ? String(localized: "继续提问…") : String(localized: "问问这篇论文，/ 快捷动作，@ 添加论文"),
                             focusRequest: controller.focusRequest,
                             onReturn: { submit(session) },
                             onArrow: { up in moveInList(session, up: up) },
                             onEscape: { dismissList() })
                    .frame(height: composerHeight)
                    .padding(.horizontal, 4)
                HStack(spacing: 2) {
                    addMenu(session)
                    agentMenu(session)
                    modelMenu(session)
                    effortMenu(session)
                    Spacer(minLength: 4)
                    sendButton(session)
                }
            }
            .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 6)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .textBackgroundColor).opacity(0.75)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
            .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
        }
        .padding(.horizontal, 10).padding(.bottom, 10).padding(.top, 2)
    }

    private func sendButton(_ session: ChatSession) -> some View {
        let empty = controller.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && controller.quotes.isEmpty
        return Group {
            if session.isRunning {
                Button { controller.stop() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 9, weight: .bold))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.primary))
                        .foregroundStyle(Color(nsColor: .textBackgroundColor))
                }
                .help("停止 (Esc)")
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("chatStop")
            } else {
                Button { controller.send() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(empty ? Color.secondary.opacity(0.35) : Color.accentColor))
                        .foregroundStyle(.white)
                }
                .help("发送 (↩)")
                .disabled(empty)
                .accessibilityIdentifier("chatSend")
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: Context chips

    @ViewBuilder
    private func contextRow(_ session: ChatSession) -> some View {
        let items = session.context.filter { $0.kind != .selection }
        if !items.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(items) { item in
                        HStack(spacing: 4) {
                            Image(systemName: ChatLabels.symbol(item.kind)).font(.system(size: 10))
                            Text(item.label).lineLimit(1).frame(maxWidth: 170, alignment: .leading)
                            if !session.isStarted {
                                Button { controller.remove(item) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(.secondary)
                                    .help("不带这项上下文")
                                    .accessibilityLabel("移除 \(item.label)")
                            }
                        }
                        .font(.system(size: 11.5))
                        .padding(.horizontal, 7).frame(height: 22)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary.opacity(0.7)))
                        .help(item.label)
                    }
                }
            }
            .frame(height: 22)
        }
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
            PillLabel(image: Image(systemName: "plus"), text: nil)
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

/// A picker under the message box: an icon and a short name, on a capsule while the pointer is over it.
struct PillLabel: View {
    let image: Image?
    let text: String?
    var busy = false

    var body: some View {
        HStack(spacing: 4) {
            if busy {
                ProgressView().controlSize(.mini)
            } else if let image {
                image
            }
            if let text { Text(text).lineLimit(1).truncationMode(.middle) }
        }
        .font(.system(size: 12))
    }
}

/// A quick action in the empty chat: what it does, under its name.
struct ChatActionRow: View {
    let skill: ReadingSkills.Skill
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: ChatLabels.symbol(skill))
                    .font(.system(size: 13))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ChatLabels.action(skill)).font(.system(size: 13))
                    Text(ChatLabels.hint(skill)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityIdentifier("chatAction-\(skill.id)")
    }
}

/// The models of one provider, in the order the agent lists them.
struct ModelGroup: Identifiable {
    let id: String
    let name: String
    let icon: String?
    var choices: [ChatConfigOption.Choice]

    static func make(_ choices: [ChatConfigOption.Choice]) -> [ModelGroup] {
        var groups: [ModelGroup] = []
        for choice in choices {
            let provider = ModelProviders.provider(of: choice.value) ?? ModelProviders.provider(of: choice.name)
            let key = provider?.name ?? ""
            if let index = groups.firstIndex(where: { $0.id == key }) {
                groups[index].choices.append(choice)
            } else {
                groups.append(ModelGroup(id: key, name: provider?.name ?? String(localized: "其他"), icon: provider?.icon, choices: [choice]))
            }
        }
        return groups
    }
}

/// Model providers' own logos, drawn at menu size.
enum ProviderLook {
    static func menuImage(_ icon: String?, size: CGFloat = 16) -> Image {
        guard let icon, let source = NSImage(named: "service-\(icon)") else { return Image(systemName: "cpu") }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            source.draw(in: rect)
            return true
        }
        // One-colour logos (OpenAI, xAI, Kimi …) take the text colour, as the menu draws them.
        image.isTemplate = source.isTemplate
        return Image(nsImage: image)
    }
}

/// History, new chat and more, in the toolbar row over the panel while 对话 is shown.
struct ChatHeaderActions: View {
    @Bindable var controller: ChatController
    @State private var showsHistory = false

    var body: some View {
        HStack(spacing: 0) {
            button("clock", help: "历史对话") { showsHistory.toggle() }
                .accessibilityIdentifier("chatHistory")
                .popover(isPresented: $showsHistory, arrowEdge: .bottom) {
                    ChatHistoryList(controller: controller) { showsHistory = false }
                }
            button("square.and.pencil", help: "新对话") { controller.newChat() }
                .accessibilityIdentifier("chatNew")
                .disabled(controller.session?.isStarted != true)
            Menu {
                Button("在终端中继续") { controller.continueInTerminal() }
                    .disabled(!controller.canContinueInTerminal)
                Button("在 Finder 中显示工作文件夹") { controller.revealWorkspace() }
                    .disabled(controller.session?.isStarted != true)
                Divider()
                Button("对话设置…") { ChatController.openAISettings() }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 34, height: 34)
            .help("更多")
        }
        .padding(.horizontal, 2)
    }

    private func button(_ symbol: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).frame(width: 34, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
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
        // One-colour logos (OpenAI, xAI, Kimi …) take the text colour, as the menu draws them.
        image.isTemplate = source.isTemplate
        return Image(nsImage: image)
    }
}

enum ChatLabels {
    static func action(_ skill: ReadingSkills.Skill) -> String {
        guard let action = skill.action else { return skill.id }
        return String(localized: String.LocalizationValue(action))
    }

    /// At most `limit` characters, the middle left out.
    static func short(_ text: String, _ limit: Int) -> String {
        guard text.count > limit else { return text }
        let half = (limit - 1) / 2
        return String(text.prefix(half)) + "…" + String(text.suffix(limit - 1 - half))
    }

    /// One line under the action's name in the empty chat.
    static func hint(_ skill: ReadingSkills.Skill) -> String {
        switch skill.id {
        case "explain-paper": String(localized: "讲清问题、方法、证据和局限")
        case "figure-table": String(localized: "看懂图表的数据和它支撑的结论")
        case "math-derivation": String(localized: "补全推导步骤，解释每个符号")
        case "critical-review": String(localized: "优点、不足和该问作者的问题")
        case "compare-papers": String(localized: "并排比较几篇论文")
        case "glossary": String(localized: "列出术语和缩写及其含义")
        case "reading-notes": String(localized: "整理成可插入笔记的阅读笔记")
        default: ""
        }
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
