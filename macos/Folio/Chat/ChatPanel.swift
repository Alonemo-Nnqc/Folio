import AppKit
import FolioAgent
import FolioChat
import FolioCore
import FolioTranslate
import SwiftUI
import UniformTypeIdentifiers

/// The reader's 对话 tab (CHAT-01…CHAT-11): the transcript, then the message box with what goes with the next message
/// (papers, quoted selections) and the agent, model and thinking level under it. History, new chat and more are in the
/// toolbar row over the panel (ChatHeaderActions).
struct ChatPanel: View {
    @Bindable var controller: ChatController
    @State private var composerHeight: CGFloat = 60
    @State private var listIndex = 0
    /// Where the "/" or "@" stands whose list was closed with Esc: it stays closed for that one.
    @State private var dismissedTrigger: Int?
    @State private var hoveringPicker = false
    /// Where the caret stands in the message box, for a "@" in the middle of what is written.
    @State private var caret: Int?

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
        // Library rows and groups dragged anywhere on the panel join the chat (CHAT-18); the web view and the message
        // box take them through ChatDrop, the rest of the panel here.
        .onDrop(of: [UTType(importedAs: "com.nnqc.folio.item"), UTType(importedAs: "com.nnqc.folio.group")],
                isTargeted: Binding(get: { controller.dropTargeted }, set: { controller.drop.targeted($0) })) { _ in
            controller.drop.perform(NSPasteboard(name: .drag))
        }
        .overlay {
            if controller.dropTargeted, controller.session != nil {
                ZStack {
                    RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
                        .fill(Color.accentColor.opacity(0.06))
                    RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    Label("松手加入对话", systemImage: "plus.circle.fill")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 12).frame(height: 30)
                        .floatingGround(in: Capsule(), glass: false)
                }
                .padding(8)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: controller.dropTargeted)
        .sheet(isPresented: $controller.addingPaper) {
            ChatPaperPicker(model: controller.model, exclude: Set(controller.session?.context.filter { $0.kind == .item }.map(\.ref) ?? [])) { items in
                controller.add(items)
            }
        }
    }

    // MARK: The picker under the message box

    /// Who answers and how (CHAT-03): the agent's logo, the model and the level; it opens the three-column picker.
    private func runPicker(_ session: ChatSession) -> some View {
        let model = controller.choices(.model)
        let loading = model == nil && (session.isConnecting || controller.loadingModels.contains(session.agent))
        // An agent chosen while the answer is being written shows here already: the next message goes to it.
        let pending = session.pendingSwitch
        let shownAgent = pending?.agent ?? session.agent
        let modelValue = pending.map { $0.model ?? "" } ?? model?.current ?? session.conversation.model ?? ""
        let modelName = pending != nil
            ? (controller.models(of: shownAgent).first { $0.value == modelValue }?.name ?? modelValue)
            : (model?.choices.first { $0.value == modelValue }?.name ?? modelValue)
        let modelText = modelName.isEmpty ? (loading && pending == nil ? String(localized: "正在读取模型…") : String(localized: "默认模型")) : ChatLabels.short(ModelProviders.shortName(modelName), 24)
        let effort = pending == nil ? controller.choices(.effort) : nil
        let effortValue = LocalAgent.effort(inModelName: modelValue) == nil ? (pending.map(\.effort) ?? effort?.current) : nil
        let effortText = effortValue.map { value in effort?.choices.first { $0.value == value }?.name ?? value }
        return Button { controller.showsPicker.toggle() } label: {
            HStack(spacing: 5) {
                AgentLook.image(shownAgent).resizable().scaledToFit().frame(width: 15, height: 15)
                Text([modelText, effortText].compactMap { $0 }.joined(separator: " · ")).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 8).frame(height: 26)
            .background(Capsule().fill(controller.showsPicker || hoveringPicker ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hoveringPicker = $0 }
        .help([AgentLook.name(shownAgent), modelName.isEmpty ? String(localized: "默认模型") : modelName, effortText].compactMap { $0 }.joined(separator: " · "))
        .accessibilityIdentifier("chatAgent")
        .popover(isPresented: $controller.showsPicker, arrowEdge: .top) {
            ChatRunPicker(controller: controller, session: session) { controller.showsPicker = false }
        }
    }

    // MARK: Body

    @ViewBuilder
    private func content(_ session: ChatSession) -> some View {
        ZStack {
            ChatTranscriptView(messages: session.messages, papers: session.papers,
                               status: session.isRunning ? (session.isConnecting ? String(localized: "正在启动 \(AgentLook.name(session.agent))…") : session.status.isEmpty ? nil : session.status) : nil,
                               notInserted: controller.notInserted, asked: controller.asked, drop: controller.drop, figures: controller.figures) { controller.handle($0) }
                .opacity(session.messages.isEmpty ? 0 : 1)
            if session.messages.isEmpty { emptyState(session) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        statusLine(session)
        bottom(session)
    }

    @ViewBuilder
    private func statusLine(_ session: ChatSession) -> some View {
        if let pending = session.pendingSwitch, session.isRunning {
            HStack(spacing: 6) {
                AgentLook.image(pending.agent).resizable().scaledToFit().frame(width: 13, height: 13)
                Text("这条回答结束后，由 \(AgentLook.name(pending.agent)) 接着回答").lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Button("撤销") { controller.select(agent: session.agent, model: nil, effort: nil) }
                    .buttonStyle(.link)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.bottom, 4)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
        // While the agent works its status shows in the transcript, where the answer will appear; here only what went
        // wrong between turns.
        if !session.isRunning, !session.status.isEmpty {
            Label(session.status, systemImage: "exclamationmark.circle")
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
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
                        .frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(aboutPapers(session) ? "与 \(AgentLook.name(session.agent)) 讨论论文" : "与 \(AgentLook.name(session.agent)) 讨论文献库")
                            .font(.system(size: 13, weight: .semibold))
                        Text(aboutPapers(session) ? "回答会标注页码，点击即可跳到原文"
                             : !controller.inLibrary && controller.suggestion != nil ? "点输入框上方的论文把它加入对话；也可以检索整个文献库"
                             : "可以检索、比较和综述你的论文，也可以整理分组和标签")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("快捷动作").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.leading, 8).padding(.bottom, 2)
                    ForEach(ReadingSkills.offered(paperCount: paperCount(session), disabled: controller.model.settings.disabledChatSkills)) { skill in
                        ChatActionRow(skill: skill) { controller.run(skill) }
                    }
                }
            }
            .padding(.horizontal, 14).padding(.top, 18).padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Right under the panel's header: the system's soft edge would fade the first lines as if they had scrolled
        // under it.
        .noTopScrollEdge()
    }

    private func bottom(_ session: ChatSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let list = popupList(session), !list.isEmpty {
                popup(list)
            }
            if !session.queue.isEmpty { queued(session) }
            VStack(alignment: .leading, spacing: 4) {
                contextRow(session)
                ForEach(Array(controller.quotes.enumerated()), id: \.offset) { index, quote in
                    HStack(alignment: .top, spacing: 6) {
                        Rectangle().fill(Color.accentColor).frame(width: 2.5).clipShape(Capsule())
                        VStack(alignment: .leading, spacing: 1) {
                            Text(quote.ref).lineLimit(3).font(.system(size: 12)).foregroundStyle(.secondary)
                            if let page = quote.page { Text("第 \(page) 页").font(.system(size: 10)).foregroundStyle(.tertiary) }
                        }
                        Spacer(minLength: 0)
                        Button { controller.quotes.remove(at: index) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).foregroundStyle(.tertiary).help("移除")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                }
                ChatComposer(text: $controller.draft, height: $composerHeight,
                             placeholder: session.isStarted ? String(localized: "继续提问…")
                                : aboutPapers(session) ? String(localized: "问问论文，/ 快捷动作，@ 添加论文") : String(localized: "问问文献库，/ 快捷动作，@ 添加论文"),
                             focusRequest: controller.focusRequest,
                             onReturn: { submit(session) },
                             onArrow: { up in moveInList(session, up: up) },
                             onEscape: { dismissList(session) },
                             onCaret: { caret = $0 },
                             drop: controller.drop)
                    .frame(height: composerHeight)
                    .padding(.horizontal, 4)
                    .onChange(of: controller.draft) { _, draft in
                        listIndex = 0
                        if trigger?.lowerBound.utf16Offset(in: draft) != dismissedTrigger { dismissedTrigger = nil }
                    }
                    .onContinuousHover { phase in if case .active = phase { NSCursor.iBeam.set() } }
                HStack(spacing: 4) {
                    addMenu(session)
                    runPicker(session)
                    Spacer(minLength: 4)
                    if let usage = session.contextUsage { ContextRing(used: usage.used, size: usage.size) }
                    sendButton(session)
                }
            }
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 8)
            // One layer: the text background and a hairline (no shadow, no see-through).
            .background(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        }
        .padding(.horizontal, 10).padding(.bottom, 10).padding(.top, 2)
    }

    private func sendButton(_ session: ChatSession) -> some View {
        let empty = controller.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && controller.quotes.isEmpty
        return HStack(spacing: 6) {
            // While an answer is being written, stop keeps its place and what is written next can be sent beside it.
            if !session.isRunning || !empty {
                Button { controller.send() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(empty ? Color.secondary.opacity(0.35) : Color.accentColor))
                        .foregroundStyle(.white)
                }
                .help(session.isRunning ? "回答结束后发送 (↩)" : "发送 (↩)")
                .disabled(empty)
                .accessibilityIdentifier("chatSend")
            }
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
            }
        }
        .buttonStyle(.plain)
    }

    /// What was asked while an answer is being written: one line each, to send at once, change or take back.
    private func queued(_ session: ChatSession) -> some View {
        VStack(spacing: 0) {
            ForEach(session.queue) { request in
                HStack(spacing: 8) {
                    Image(systemName: session.isRunning ? "clock" : "pause.circle").font(.system(size: 11)).foregroundStyle(.tertiary)
                        .help(session.isRunning ? "回答结束后发送" : "已暂停，点“立即发送”继续")
                    Text(verbatim: request.display ?? (request.text.isEmpty ? request.quotes.first?.ref ?? "" : request.text))
                        .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 2) {
                        queueButton("arrow.up", "立即发送") { controller.sendNow(request.id) }
                        if request.display == nil { queueButton("pencil", "编辑") { controller.editQueued(request.id) } }
                        queueButton("xmark", "移除") { session.unqueue(request.id) }
                    }
                }
                .padding(.leading, 10).padding(.trailing, 6).frame(height: 28)
            }
        }
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(.quaternary.opacity(0.5)))
        .accessibilityIdentifier("chatQueue")
    }

    private func queueButton(_ symbol: String, _ help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .help(help).accessibilityLabel(help)
    }

    /// Papers the chat reads: its papers, and the papers of its groups and tags.
    private func paperCount(_ session: ChatSession) -> Int {
        let snapshot = controller.model.snapshot
        var ids: Set<String> = []
        for item in session.context {
            switch item.kind {
            case .item: ids.insert(item.ref)
            case .group: for group in snapshot.groupAndDescendants(item.ref) { ids.formUnion(snapshot.groupItems[group] ?? []) }
            case .tag: ids.formUnion(snapshot.tagItems[item.ref] ?? [])
            default: break
            }
        }
        return ids.count
    }

    /// The chat is about papers (those added to it), not the library as a whole.
    private func aboutPapers(_ session: ChatSession) -> Bool { session.context.contains { $0.kind != .selection } }

    // MARK: Context chips

    /// What the chat reads, and dashed, what this window offers (the paper being read, the library's selection): a click
    /// adds it.
    @ViewBuilder
    private func contextRow(_ session: ChatSession) -> some View {
        let items = session.context.filter { $0.kind != .selection }
        let suggestion = controller.suggestion
        if !items.isEmpty || suggestion != nil {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    // First, so it is in view however many papers the chat has.
                    if let suggestion { suggestionChip(suggestion) }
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
                        .font(.system(size: 11))
                        .padding(.horizontal, 7).frame(height: 22)
                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(.quaternary.opacity(0.7)))
                        .help(item.label)
                    }
                }
            }
            .frame(height: 22)
        }
    }

    private func suggestionChip(_ suggestion: (label: String, symbol: String, items: [ChatContextItem])) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        return Button { controller.add(suggestion.items) } label: {
            HStack(spacing: 4) {
                Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                Image(systemName: suggestion.symbol).font(.system(size: 10))
                Text(suggestion.label).lineLimit(1).frame(maxWidth: 170, alignment: .leading)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7).frame(height: 22)
            .overlay(shape.inset(by: 0.5).stroke(.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 2.5])))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(String(localized: "加入对话：\(suggestion.items.map(\.label).joined(separator: "、"))"))
        .accessibilityLabel(String(localized: "加入对话：\(suggestion.items.map(\.label).joined(separator: "、"))"))
        .accessibilityIdentifier("chatSuggestion")
    }

    private func addMenu(_ session: ChatSession) -> some View {
        Menu {
            Button("文献库中的论文…") { controller.addingPaper = true }
            if let paper = controller.paperItem(controller.itemId), !session.context.contains(where: { $0.id == paper.id }) {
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
        case skill(ChatSkillLibrary.OwnSkill)
        case command(ChatCommand)
        case paper(Item)

        var id: String {
            switch self {
            case .action(let skill): "a:" + skill.id
            case .skill(let skill): "s:" + skill.id
            case .command(let command): "c:" + command.name
            case .paper(let item): "p:" + item.id
            }
        }
    }

    /// The "/…" or "@…" being written.
    private var trigger: Range<String.Index>? { ChatDraft.trigger(in: controller.draft, caret: caret) }

    /// What the draft asks for: "/…" lists quick actions and the agent's commands, "@…" lists papers.
    private func popupList(_ session: ChatSession) -> [ListEntry]? {
        let draft = controller.draft
        guard let trigger, trigger.lowerBound.utf16Offset(in: draft) != dismissedTrigger else { return nil }
        let query = draft[trigger].dropFirst().lowercased()
        if draft[trigger].hasPrefix("/") {
            let actions = ReadingSkills.offered(paperCount: paperCount(session), disabled: controller.model.settings.disabledChatSkills)
                .filter { query.isEmpty || ChatLabels.action($0).lowercased().contains(query) || $0.id.contains(query) }
                .map(ListEntry.action)
            let own = session.ownSkills
            let skills = own.filter { query.isEmpty || $0.name.lowercased().contains(query) || $0.id.contains(query) }.map(ListEntry.skill)
            // Agents that know the skills list them too, some as "skill:name".
            let listed = Set(own.flatMap { [$0.id, "skill:" + $0.id] })
            let commands = session.commands.filter { !listed.contains($0.name) && (query.isEmpty || $0.name.lowercased().hasPrefix(query)) }.prefix(30).map(ListEntry.command)
            return actions + skills + commands
        }
        return controller.model.snapshot.items.values
            .filter { !$0.isTrashed && (query.isEmpty || $0.title.lowercased().contains(query)) }
            .sorted { $0.dateModified > $1.dateModified }
            .prefix(8)
            .map(ListEntry.paper)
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
                                case .skill(let skill):
                                    Image(systemName: "book.closed").frame(width: 16)
                                    Text(verbatim: skill.name).lineLimit(1).layoutPriority(1)
                                    Text(verbatim: skill.description).foregroundStyle(.secondary).lineLimit(1)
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
                            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(index == selected ? Color.accentColor.opacity(0.18) : .clear))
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
            .floatingGround(in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous), glass: false)
            .onChange(of: selected) { _, index in proxy.scrollTo(list[index].id) }
        }
    }

    private func pick(_ entry: ListEntry) {
        listIndex = 0
        switch entry {
        case .action(let skill):
            controller.draft = ""
            controller.run(skill)
        case .skill(let skill):
            controller.draft = "/" + skill.id + " "
        case .command(let command):
            controller.draft = "/" + command.name + " "
        case .paper(let item):
            if let trigger { controller.draft.removeSubrange(trigger) }
            controller.add([ChatContextItem(kind: .item, ref: item.id, label: item.title)])
        }
        controller.focusComposer()
    }

    private func submit(_ session: ChatSession) -> Bool {
        if let list = popupList(session), !list.isEmpty {
            pick(list[min(listIndex, list.count - 1)])
            return true
        }
        controller.send()
        return true
    }

    private func moveInList(_ session: ChatSession, up: Bool) -> Bool {
        guard let list = popupList(session), !list.isEmpty else { return false }
        listIndex = up ? max(0, min(listIndex, list.count - 1) - 1) : min(list.count - 1, listIndex + 1)
        return true
    }

    /// Esc: closes the list and leaves what is written; else stops the answer.
    private func dismissList(_ session: ChatSession) -> Bool {
        if popupList(session)?.isEmpty == false {
            dismissedTrigger = trigger?.lowerBound.utf16Offset(in: controller.draft)
            return true
        }
        guard session.isRunning else { return false }
        controller.stop()
        return true
    }

    private var noAgents: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.text.bubble.right").font(.system(size: 28, weight: .light)).foregroundStyle(.tertiary)
            Text("这台 Mac 上没有找到智能体").font(.headline)
            Text("安装 Claude Code、Codex、Gemini CLI 等任一命令行智能体并登录后，即可在这里与它讨论论文。")
                .multilineTextAlignment(.center).font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("重新检测") { controller.hub.refreshAgents() }
                Button("智能体设置…") { ChatController.openAISettings() }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// How full the agent's context is: a small ring by the send button, orange when little is left.
struct ContextRing: View {
    let used: Int
    let size: Int

    private var share: Double { min(1, Double(used) / Double(size)) }
    private var words: String {
        func short(_ tokens: Int) -> String { tokens >= 1_000_000 ? "\((Double(tokens) / 1_000_000).formatted(.number.precision(.fractionLength(0...1))))M" : "\(Int((Double(tokens) / 1000).rounded()))K" }
        return String(localized: "上下文已用 \("\(Int((share * 100).rounded()))%")（\(short(used)) / \(short(size))）")
    }

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 2)
            Circle().trim(from: 0, to: max(share, 0.02)).stroke(share > 0.8 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 13, height: 13)
        .frame(width: 24, height: 26).contentShape(Rectangle())
        .help(words)
        .accessibilityElement().accessibilityLabel(words)
        .accessibilityIdentifier("chatContextUsage")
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
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ChatLabels.action(skill)).font(.system(size: 13))
                    Text(ChatLabels.hint(skill)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear)))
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
    /// The logo for SwiftUI; one-colour logos follow the text colour.
    static func image(_ icon: String?) -> Image {
        guard let icon, NSImage(named: "service-\(icon)") != nil else { return Image(systemName: "cube") }
        return Image("service-\(icon)")
    }

    static func menuImage(_ icon: String?, size: CGFloat = 16) -> Image {
        guard let icon, let source = NSImage(named: "service-\(icon)") else { return Image(systemName: "cube") }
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
    /// In a narrow panel: all of them in the one menu.
    var compact = false

    var body: some View {
        HStack(spacing: 0) {
            if !compact {
                button("clock", help: "历史对话") { controller.showsHistory.toggle() }
                    .accessibilityIdentifier("chatHistory")
                button("square.and.pencil", help: "新对话") { controller.newChat() }
                    .accessibilityIdentifier("chatNew")
                    .disabled(controller.session?.isStarted != true)
            }
            Menu {
                if compact {
                    Button("新对话") { controller.newChat() }.disabled(controller.session?.isStarted != true)
                    // Once the menu is gone.
                    Button("历史对话") { DispatchQueue.main.async { controller.showsHistory = true } }
                    Divider()
                }
                // The library's chat about papers: on in a reader, beside the paper (the same chat there).
                if controller.inLibrary, let papers = controller.session?.context.filter({ $0.kind == .item }), !papers.isEmpty {
                    if papers.count == 1 {
                        Button("在阅读器中继续") { LibraryChat.continueInReader(controller, itemId: papers[0].ref) }
                    } else {
                        Menu("在阅读器中继续") {
                            ForEach(papers, id: \.ref) { paper in
                                Button(ChatLabels.short(paper.label, 48)) { LibraryChat.continueInReader(controller, itemId: paper.ref) }
                            }
                        }
                    }
                }
                Button("在终端中继续") { controller.continueInTerminal() }
                    .disabled(!controller.canContinueInTerminal)
                if controller.canContinueInTerminal, let note = controller.terminalNote { Text(note) }
                Button("在 Finder 中显示工作文件夹") { controller.revealWorkspace() }
                    .disabled(controller.session?.isStarted != true)
                Divider()
                Button("对话设置…") { ChatController.openAISettings() }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 15))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 34, height: 34)
            .help("更多")
        }
        .popover(isPresented: $controller.showsHistory, arrowEdge: .bottom) {
            ChatHistoryList(controller: controller) { controller.showsHistory = false }
        }
        .padding(.horizontal, compact ? 0 : 2)
    }

    private func button(_ symbol: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15)).frame(width: 34, height: 34).contentShape(Rectangle())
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

    /// How the transcript shows an answer's agent (CHAT-16): its name, and its logo as a PNG data URL (a one-colour
    /// logo is drawn by the page in the text colour).
    @MainActor static func transcriptLook(_ raw: String) -> [String: JSONValue] {
        if let cached = looks[raw] { return cached }
        guard let agent = LocalAgent(rawValue: raw) else { return ["name": .string(raw)] }
        var look: [String: JSONValue] = ["name": .string(AgentLook.name(agent))]
        if let source = NSImage(named: "service-\(agent.serviceID)") {
            let size = NSSize(width: 39, height: 39)
            let image = NSImage(size: size, flipped: false) { rect in source.draw(in: rect); return true }
            if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                look["icon"] = .string("data:image/png;base64," + png.base64EncodedString())
                look["template"] = .bool(source.isTemplate)
            }
        }
        looks[raw] = look
        return look
    }

    @MainActor private static var looks: [String: [String: JSONValue]] = [:]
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
        case "explain-paper": String(localized: "讲透它要解决的矛盾、关键想法和每个模块为何有效")
        case "figure-tour": String(localized: "在论文的框架图上标出每个模块并逐个讲解")
        case "code-walkthrough": String(localized: "对照官方代码讲清每个模块怎么实现")
        case "figure-table": String(localized: "看懂图表的数据和它支撑的结论")
        case "math-derivation": String(localized: "补全推导步骤，解释每个符号")
        case "critical-review": String(localized: "优点、不足和该问作者的问题")
        case "compare-papers": String(localized: "并排比较几篇论文")
        case "glossary": String(localized: "列出术语和缩写及其含义")
        case "reading-notes": String(localized: "整理成可插入笔记的阅读笔记")
        case "literature-review": String(localized: "按主题梳理几篇论文的异同和脉络")
        case "organize-library": String(localized: "先给出分组方案，同意后才改动文献库")
        case "find-related": String(localized: "在文献库里找相关的论文，未读的在前")
        case "reading-list": String(localized: "排出阅读顺序和每篇的读法")
        default: ""
        }
    }

    static func symbol(_ skill: ReadingSkills.Skill) -> String {
        switch skill.id {
        case "explain-paper": "book.pages"
        case "figure-tour": "point.topleft.down.to.point.bottomright.curvepath"
        case "code-walkthrough": "chevron.left.forwardslash.chevron.right"
        case "figure-table": "chart.bar.xaxis"
        case "math-derivation": "function"
        case "critical-review": "checklist"
        case "compare-papers": "rectangle.split.2x1"
        case "glossary": "character.book.closed"
        case "reading-notes": "note.text"
        case "literature-review": "doc.on.doc"
        case "organize-library": "folder.badge.gearshape"
        case "find-related": "doc.text.magnifyingglass"
        case "reading-list": "list.number"
        default: "text.bubble"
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
}

extension View {
    /// No soft fade at the top of a scroll view that starts right under a header of its own.
    @ViewBuilder
    func noTopScrollEdge() -> some View {
        if #available(macOS 26, *) { scrollEdgeEffectHidden(true, for: .top) } else { self }
    }
}

#if DEBUG
extension ChatPanel {
    /// How narrow each part of the panel can be (-FolioPreviewPanelMin).
    @MainActor func debugMinimums() -> [String] {
        guard let session = controller.session else { return ["no session"] }
        func minimum(_ view: some View) -> CGFloat { NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 1, height: 2000)).width }
        return [
            "panel \(minimum(self))",
            "bottom \(minimum(bottom(session)))",
            "runPicker \(minimum(runPicker(session)))",
            "addMenu \(minimum(addMenu(session)))",
            "send \(minimum(sendButton(session)))",
            "context \(minimum(contextRow(session)))",
            "empty \(minimum(emptyState(session)))",
            "status \(minimum(statusLine(session)))",
        ]
    }
}
#endif
