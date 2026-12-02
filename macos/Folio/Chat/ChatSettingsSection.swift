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

    static var adaptersFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Folio/Adapters", directoryHint: .isDirectory)
    }

    var body: some View {
        mainSection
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
            Picker("权限", selection: $settings.chatAccess) {
                Text("完全权限").tag("full")
                Text("只读").tag("readOnly")
                Text("跟随智能体自身的设置").tag("followAgent")
            }
            Text(settings.chatAccess == "readOnly"
                 ? "智能体可以阅读和检索；写文件、运行命令、修改文献库前都会先询问"
                 : settings.chatAccess == "followAgent"
                 ? "按各智能体自己的权限设置运行，可能不经询问就修改文件"
                 : "智能体可以直接写文件、运行命令、修改文献库，不再逐项询问")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("新对话自动带上当前论文", isOn: $settings.chatAttachPaper)
            Picker("回答语言", selection: $settings.chatLanguage) {
                Text("跟随提问").tag("")
                Text("中文").tag("zh-Hans")
                Text("English").tag("en")
            }
            LabeledContent("自定义技能") {
                HStack {
                    if settings.chatSkillsFolder.isEmpty {
                        Text("未设置").foregroundStyle(.secondary)
                    } else {
                        Text((settings.chatSkillsFolder as NSString).abbreviatingWithTildeInPath)
                            .font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                        Button("清除") { settings.chatSkillsFolder = "" }
                    }
                    Button("选择…") { chooseSkillsFolder() }
                }
            }
            .help("一个包含若干技能文件夹（各有 SKILL.md）的文件夹，会复制到每个对话中")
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

    private func chooseSkillsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = String(localized: "选择包含技能文件夹的文件夹")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.chatSkillsFolder = url.path
    }
}
