import AppKit
import FolioChat
import FolioTranslate
import SwiftUI

/// 设置 ▸ AI ▸ 阅读对话 (CHAT-14).
struct ChatSettingsSection: View {
    @Bindable var settings: AppSettings
    @State private var agents: [LocalAgent] = []
    @State private var ampState = AdapterState.unknown
    @State private var confirmingAmp = false

    enum AdapterState: Equatable { case unknown, missing, installing, installed, failed(String) }

    /// The user's own skills, imported (CHAT-19).
    static var skillsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Folio/Skills", directoryHint: .isDirectory)
    }
    @State private var ownSkills: [ChatSkillLibrary.OwnSkill] = []
    @State private var importError: String?

    static var adaptersFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Folio/Adapters", directoryHint: .isDirectory)
    }

    var body: some View {
        mainSection
        skillsSection
        if !agents.isEmpty {
            Section {
                ForEach(agents, id: \.rawValue) { agent in
                    Toggle(isOn: shownBinding(agent)) {
                        Label {
                            Text(AgentLook.name(agent))
                        } icon: {
                            AgentLook.image(agent).resizable().scaledToFit().frame(width: 18, height: 18)
                        }
                    }
                }
            } header: {
                Text("对话中提供的智能体")
            } footer: {
                Text("关掉的智能体不出现在对话的选择框中；都关掉时提供全部")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var mainSection: some View {
        Section {
            Picker("新对话使用的智能体", selection: $settings.chatAgent) {
                Text("上次使用的").tag("")
                ForEach(agents, id: \.rawValue) { agent in
                    Label { Text(AgentLook.name(agent)) } icon: { AgentLook.menuImage(agent) }.tag(agent.rawValue)
                }
            }
            Picker(selection: $settings.chatAccess) {
                Text("完全权限").tag("full")
                Text("只读").tag("readOnly")
                Text("跟随智能体自身的设置").tag("followAgent")
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("权限")
                    Text(settings.chatAccess == "readOnly"
                         ? "智能体可以阅读和检索；写文件、运行命令、修改文献库前都会先询问"
                         : settings.chatAccess == "followAgent"
                         ? "按各智能体自己的权限设置运行，可能不经询问就修改文件"
                         : "智能体可以直接写文件、运行命令、修改文献库，不再逐项询问")
                        .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Picker("回答语言", selection: $settings.chatLanguage) {
                Text("跟随提问").tag("")
                Text("中文").tag("zh-Hans")
                Text("English").tag("en")
            }
            if agents.contains(.amp) || ampState == .installed {
                LabeledContent("Amp 对话组件") { ampControls }
            }
        } header: {
            Text("阅读对话")
        } footer: {
            Text("在阅读器右侧栏的\"对话\"中使用本机的智能体讨论论文。对话不会改动智能体的全局配置")
                .font(.callout).foregroundStyle(.secondary)
        }
        .task {
            agents = await Task.detached { LocalAgent.installed() }.value
            ampState = ChatAdapters.installed(.amp, in: Self.adaptersFolder) != nil ? .installed : .missing
        }
        .confirmationDialog("下载 Amp 的 ACP 组件？", isPresented: $confirmingAmp) {
            Button("下载") { installAmp() }
            Button("取消", role: .cancel) {}
        } message: {
            if let adapter = ChatAdapters.adapter(for: .amp) {
                Text("从 \(adapter.repository) 下载 \(adapter.name) \(adapter.version)（\(adapter.license)，约 20 MB），校验后放在 Folio 的支持文件夹中。没有它，Amp 只能一问一答。")
            }
        }
    }

    @ViewBuilder
    private var ampControls: some View {
        switch ampState {
        case .unknown:
            ProgressView().controlSize(.small)
        case .missing:
            Button("下载组件…") { confirmingAmp = true }
        case .installing:
            HStack { ProgressView().controlSize(.small); Text("正在下载…").foregroundStyle(.secondary) }
        case .installed:
            HStack {
                Label("已安装", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Button("移除") {
                    ChatAdapters.remove(.amp, in: Self.adaptersFolder)
                    ampState = .missing
                }
            }
        case .failed(let message):
            HStack {
                Text(message).foregroundStyle(.red).lineLimit(2)
                Button("重试") { installAmp() }
            }
        }
    }

    /// On: the chat offers the agent (settings keep the ones turned off).
    private func shownBinding(_ agent: LocalAgent) -> Binding<Bool> {
        Binding {
            !settings.chatHiddenAgents.split(separator: ",").contains(Substring(agent.rawValue))
        } set: { shown in
            var hidden = settings.chatHiddenAgents.split(separator: ",").map(String.init).filter { $0 != agent.rawValue }
            if !shown { hidden.append(agent.rawValue) }
            settings.chatHiddenAgents = hidden.joined(separator: ",")
        }
    }

    private func installAmp() {
        ampState = .installing
        Task {
            do {
                _ = try await ChatAdapters.install(.amp, in: Self.adaptersFolder)
                ampState = .installed
            } catch {
                ampState = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Skills (CHAT-19)

    private var skillsSection: some View {
        Section {
            ForEach(ReadingSkills.all) { skill in
                Toggle(isOn: skillBinding(skill.id)) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(skill.action.map { String(localized: String.LocalizationValue($0)) } ?? skill.id)
                        let hint = ChatLabels.hint(skill)
                        if !hint.isEmpty { Text(hint).font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
            }
            ForEach(ownSkills) { skill in
                Toggle(isOn: skillBinding(skill.id)) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(skill.name)
                                Text("自己的").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().fill(.quaternary))
                            }
                            if !skill.description.isEmpty {
                                Text(skill.description).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        Spacer(minLength: 4)
                        Button { removeSkill(skill) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help("移除这个技能")
                    }
                }
            }
            HStack {
                Button("导入技能…") { importSkills() }
                Button("在 Finder 中显示") {
                    try? FileManager.default.createDirectory(at: Self.skillsFolder, withIntermediateDirectories: true)
                    NSWorkspace.shared.activateFileViewerSelecting([Self.skillsFolder])
                }
                if let importError { Text(importError).font(.callout).foregroundStyle(.red).lineLimit(2) }
            }
        } header: {
            Text("技能")
        } footer: {
            Text("Folio 自带的技能教智能体怎样帮你读懂论文；关掉的技能不再交给智能体，也不出现在快捷动作里。也可以导入自己的技能：一个含有 SKILL.md 的文件夹（或一组这样的文件夹）")
                .font(.callout).foregroundStyle(.secondary)
        }
        .task { ownSkills = ChatSkillLibrary.list(in: Self.skillsFolder) }
    }

    /// On: the skill goes to the agents (and its quick action shows).
    private func skillBinding(_ id: String) -> Binding<Bool> {
        Binding {
            !settings.disabledChatSkills.contains(id)
        } set: { on in
            var off = settings.disabledChatSkills
            if on { off.remove(id) } else { off.insert(id) }
            settings.chatDisabledSkills = off.sorted().joined(separator: ",")
        }
    }

    private func importSkills() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "选择技能文件夹（含 SKILL.md），或放着几个技能的文件夹")
        guard panel.runModal() == .OK else { return }
        importError = nil
        for url in panel.urls {
            do { try ChatSkillLibrary.importSkills(from: url, into: Self.skillsFolder) } catch { importError = error.localizedDescription }
        }
        ownSkills = ChatSkillLibrary.list(in: Self.skillsFolder)
    }

    private func removeSkill(_ skill: ChatSkillLibrary.OwnSkill) {
        try? ChatSkillLibrary.remove(skill)
        ownSkills = ChatSkillLibrary.list(in: Self.skillsFolder)
    }
}
