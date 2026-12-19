import AppKit
import FolioAgent
import FolioTranslate
import SwiftUI

/// 设置 ▸ 智能体: the agents in Folio's own chats, and what they all share: the rules, the memory and the skills.
struct AISettingsPane: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form { ChatSettingsSection(settings: settings) }
            .settingsForm()
    }
}

/// 设置 ▸ MCP (AI-04): Folio for agents outside it: its MCP server and skill, installed per agent with one switch each.
struct MCPSettingsPane: View {
    @Bindable var settings: AppSettings
    @State private var integration = AIIntegration.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settings.aiAllowWrites) {
                    SettingLabel("允许 AI 修改文献库", "关闭后智能体只能检索和读取，不能添加、整理或修改文献")
                }
                LabeledContent {
                    HStack {
                        serverCheckLabel
                        Button("检查") { integration.checkServer() }
                            .disabled(integration.serverCheck == .running)
                            .help("像智能体一样启动 folio-cli，完成握手并读取文献库")
                    }
                } label: {
                    SettingLabel("MCP 服务器", "32 个工具：检索、读取全文与批注、生成引用、整理文献库")
                }
                LabeledContent {
                    Button("在 Finder 中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: AIIntegration.cliPath)])
                    }
                } label: {
                    RowLabel(spacing: 3) {
                        Text("命令行工具 folio-cli")
                        Text((shownCLIPath as NSString).abbreviatingWithTildeInPath)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(shownCLIPath)
                    }
                }
            } header: {
                Text("Folio 的 AI 接口")
            }

            Section {
                if integration.statuses.isEmpty {
                    HStack { ProgressView().controlSize(.small); Text("正在检测…").foregroundStyle(.secondary) }
                } else if integration.detected.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("没有在这台 Mac 上找到可用的智能体")
                        Text("支持 \(AgentIntegrator.catalog.map(\.name).joined(separator: "、"))\n安装后点\"重新检测\"")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(integration.detected) { status in
                    AgentRow(status: status, integration: integration)
                }
            } header: {
                HStack(spacing: 8) {
                    Text("这台 Mac 上的智能体")
                    Spacer()
                    RedetectButton(isChecking: integration.isDetecting, result: integration.detectionResult,
                                   help: String(localized: "重新查找已安装的智能体（安装或卸载后使用）")) {
                        integration.detect(userInitiated: true)
                    }
                }
            }

            Section {
                LabeledContent {
                    Button("拷贝 MCP 配置") { integration.copyManualConfiguration() }
                } label: {
                    SettingLabel("其他支持 MCP 的应用", "VS Code、Zed、Windsurf 等：粘贴到它们的 MCP 配置中")
                }
                LabeledContent {
                    HStack {
                        Button("导出技能文件夹…") { integration.exportSkill(asZip: false, window: NSApp.keyWindow) }
                        Button("导出技能包（.zip）…") { integration.exportSkill(asZip: true, window: NSApp.keyWindow) }
                    }
                } label: {
                    SettingLabel("Folio 技能", "教智能体如何找论文、准确引用，以及哪些操作要先问你")
                }
            } header: {
                Text("手动配置")
            }
        }
        .settingsForm()
        .onAppear { integration.detect() }
    }

    /// Where folio-cli is; screenshots of a Debug build show where an installed Folio keeps it (-FolioPreviewCLIPath).
    private var shownCLIPath: String { UserDefaults.standard.string(forKey: "FolioPreviewCLIPath") ?? AIIntegration.cliPath }

    @ViewBuilder
    private var serverCheckLabel: some View {
        switch integration.serverCheck {
        case .idle:
            EmptyView()
        case .running:
            ProgressView().controlSize(.small)
        case .passed(let text):
            Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(CheckLabelStyle())
        case .warning(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).labelStyle(CheckLabelStyle())
        case .failed(let text):
            Label(text, systemImage: "xmark.octagon.fill").foregroundStyle(.red).labelStyle(CheckLabelStyle())
        }
    }
}

/// A coloured status symbol with secondary, wrapping text.
private struct CheckLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            configuration.icon
            configuration.title.foregroundStyle(.secondary).font(.callout).lineLimit(3).textSelection(.enabled)
        }
        .frame(maxWidth: 420, alignment: .trailing)
    }
}

struct AgentRow: View {
    let status: AgentStatus
    let integration: AIIntegration

    var body: some View {
        let descriptor = status.descriptor
        // One form row: the agent on the left, its two switches on the right.
        LabeledContent {
            HStack(spacing: 14) {
                if integration.busy.contains(status.id) {
                    ProgressView().controlSize(.small)
                }
                toggle("MCP", isOn: status.mcpInstalled, available: descriptor.mcp != nil,
                       help: status.mcpInstalled ? String(localized: "Folio 已添加到 \(descriptor.name) 的 MCP 服务器") : String(localized: "为 \(descriptor.name) 添加 Folio MCP 服务器")) {
                    integration.setMCP($0, for: status)
                }
                toggle(String(localized: "技能"), isOn: status.skillInstalled, available: descriptor.supportsSkills,
                       help: descriptor.supportsSkills ? String(localized: "为 \(descriptor.name) 安装 Folio 技能") : (descriptor.skillNote ?? String(localized: "不支持技能"))) {
                    integration.setSkill($0, for: status)
                }
            }
            .disabled(integration.busy.contains(status.id))
        } label: {
            HStack(spacing: 10) {
                icon
                VStack(alignment: .leading, spacing: 2) {
                    Text(descriptor.name)
                    if let found {
                        Text(found)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if status.mcpInstalled || status.skillInstalled, AIIntegration.inlineHints.contains(descriptor.id),
                       let hint = AIIntegration.hints[descriptor.id] {
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .centersRowControl()
        }
        .help([details, AIIntegration.inlineHints.contains(descriptor.id) ? nil : AIIntegration.hints[descriptor.id]]
                .compactMap { $0 }.joined(separator: "\n"))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(descriptor.name)
        .contextMenu {
            if status.mcpConfigPath != nil {
                Button("在 Finder 中显示配置文件") { integration.revealConfiguration(status) }
            }
        }
    }

    /// "~/.local/bin/claude · 2.1.3": where the agent is and the version it reported.
    private var found: String? {
        guard let location = status.location else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = location.hasPrefix(home + "/") ? "~" + location.dropFirst(home.count) : location
        return status.version.map { "\(path) · \($0)" } ?? path
    }

    /// Where Folio's entries live for this agent, once installed.
    private var details: String? {
        var parts: [String] = []
        if status.mcpInstalled, let path = status.mcpConfigPath {
            parts.append(status.mcpNeedsUpdate ? String(localized: "MCP：\(path)（指向的 folio-cli 已不存在）") : String(localized: "MCP：\(path)"))
        }
        if let folder = status.skillFolder {
            parts.append(folder == AgentIntegrator.sharedSkillsFolder ? String(localized: "技能：~/\(folder)（共享）") : String(localized: "技能：~/\(folder)"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var icon: some View {
        if status.isApp, let location = status.location {
            // App icons carry their own margin; a little larger so they match the tiles.
            Image(nsImage: NSWorkspace.shared.icon(forFile: location))
                .resizable()
                .frame(width: 32, height: 32)
                .padding(-2)
        } else {
            AgentLogoTile(id: status.id)
        }
    }

    /// "MCP ⏻" — the caption beside a small switch (a bare Toggle in a Form would become its own row).
    private func toggle(_ title: String, isOn: Bool, available: Bool, help: String,
                        action: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.callout)
                .foregroundStyle(available ? .primary : .tertiary)
            Toggle(title, isOn: Binding(get: { isOn }, set: { action($0) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .disabled(!available)
        }
        .fixedSize()
        .help(help)
    }
}

/// A command-line agent's official logo on an app-icon-like tile, so every row has the same visual weight.
/// Logos that are tiles themselves (Codex, Gemini CLI, Kiro) fill it; plain marks sit on a neutral tile and
/// follow light and dark mode.
struct AgentLogoTile: View {
    let id: String
    @Environment(\.colorScheme) private var colorScheme

    private static let size: CGFloat = 28
    private static let fullBleed: Set<String> = ["codex", "gemini-cli", "kiro"]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.size * 0.24, style: .continuous)
        Group {
            if NSImage(named: "agent-\(id)") == nil {
                // The agents that are translation services too have that service's logo.
                if let service = LocalAgent(rawValue: id).map({ "service-\($0.serviceID)" }), NSImage(named: service) != nil {
                    Image(service).resizable().interpolation(.high)
                        .frame(width: Self.size * 0.72, height: Self.size * 0.72)
                } else {
                    Image(systemName: "terminal")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            } else if Self.fullBleed.contains(id) {
                Image("agent-\(id)").resizable().interpolation(.high)
            } else {
                Image("agent-\(id)")
                    .resizable()
                    .interpolation(.high)
                    .foregroundStyle(.primary)
                    .frame(width: Self.size * 0.66, height: Self.size * 0.66)
            }
        }
        .frame(width: Self.size, height: Self.size)
        .background(colorScheme == .dark ? Color(white: 0.20) : Color.white, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10), lineWidth: 0.5))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.3 : 0.08), radius: 0.5, y: 0.5)
        .accessibilityHidden(true)
    }
}
