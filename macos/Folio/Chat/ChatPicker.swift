import AppKit
import FolioChat
import FolioTranslate
import SwiftUI

/// Who answers and how (CHAT-03), chosen left to right in three columns: the agent, one of its models (by provider,
/// with each provider's logo), and a thinking level in the agent's own words. Choosing a level, or a model without
/// levels, applies all three and closes the panel. The agent can change at any time (CHAT-16); while an answer is being
/// written, the one chosen takes over when it ends.
struct ChatRunPicker: View {
    @Bindable var controller: ChatController
    let session: ChatSession
    let close: () -> Void
    @State private var agent: LocalAgent
    @State private var model: String?

    init(controller: ChatController, session: ChatSession, close: @escaping () -> Void) {
        self.controller = controller
        self.session = session
        self.close = close
        _agent = State(initialValue: session.nextAgent)
        _model = State(initialValue: session.pendingSwitch.map(\.model) ?? controller.choices(.model)?.current ?? session.conversation.model)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                agentsColumn.frame(width: 225)
                Divider()
                modelsColumn.frame(width: 250)
                Divider()
                levelsColumn.frame(width: 135)
            }
            .frame(height: 330)
            Divider()
            HStack(spacing: 10) {
                if session.isRunning && agent != session.agent {
                    Label("当前回答结束后由 \(AgentLook.name(agent)) 接着回答", systemImage: "clock.arrow.circlepath").foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                } else if session.isStarted && agent != session.agent {
                    Label("之前的对话会一并交给 \(AgentLook.name(agent))", systemImage: "arrow.left.arrow.right").foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                }
                Spacer()
                SettingsGlyph { close(); ChatController.openAISettings() }
            }
            .font(.system(size: 11))
            .padding(.leading, 12).padding(.trailing, 6).frame(height: 32)
        }
        .onAppear { controller.loadAllModels() }
    }

    // MARK: Columns

    private var agentsColumn: some View {
        column("智能体") {
            ForEach(controller.agents, id: \.self) { item in
                PickerRow(selected: item == agent, current: item == session.nextAgent, disabled: false, hasMore: true) {
                    AgentLook.image(item).resizable().scaledToFit().frame(width: 18, height: 18)
                } title: {
                    Text(AgentLook.name(item))
                } action: {
                    agent = item
                    model = item == session.agent ? (controller.choices(.model)?.current ?? session.conversation.model)
                        : item == session.pendingSwitch?.agent ? session.pendingSwitch?.model : controller.model.settings.chatModels[item.rawValue]
                }
            }
        }
    }

    private var modelsColumn: some View {
        let all = controller.models(of: agent)
        let groups = ModelGroup.make(all)
        let currentModel = agent == session.pendingSwitch?.agent ? session.pendingSwitch?.model
            : agent == session.agent && session.pendingSwitch == nil ? (controller.choices(.model)?.current ?? session.conversation.model) : nil
        return column("模型") {
            if all.isEmpty {
                if controller.loadingModels.contains(agent) || (agent == session.agent && session.isConnecting) {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("正在读取模型…") }
                        .foregroundStyle(.secondary).font(.system(size: 12)).padding(8)
                }
                modelRow(nil, name: String(localized: "默认模型"), icon: nil, current: agent == session.nextAgent)
            } else {
                ForEach(groups) { group in
                    if groups.count > 1 {
                        Text(group.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 2)
                    }
                    ForEach(group.choices, id: \.value) { choice in
                        modelRow(choice.value, name: ModelProviders.shortName(choice.name), icon: group.icon, current: choice.value == currentModel)
                    }
                }
            }
        }
    }

    private func modelRow(_ value: String?, name: String, icon: String?, current: Bool) -> some View {
        let levels = controller.efforts(of: agent, model: value)
        return PickerRow(selected: value == model, current: current, disabled: false, hasMore: !levels.isEmpty) {
            ProviderLook.image(icon).resizable().scaledToFit().frame(width: 16, height: 16)
        } title: {
            Text(name).lineLimit(1).truncationMode(.middle)
        } action: {
            model = value
            if levels.isEmpty { apply(level: nil) }
        }
        .help(value ?? "")
    }

    private var levelsColumn: some View {
        let levels = controller.efforts(of: agent, model: model)
        let currentLevel: String? = if let pending = session.pendingSwitch {
            agent == pending.agent && model == pending.model ? pending.effort : nil
        } else if agent == session.agent && model == (controller.choices(.model)?.current ?? session.conversation.model) {
            controller.choices(.effort)?.current ?? session.conversation.effort
        } else {
            nil
        }
        return column("思考强度") {
            if levels.isEmpty {
                Text(LocalAgent.effort(inModelName: model) != nil ? "模型名已含思考强度" : "这个模型没有可选的思考强度")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(8)
            } else {
                ForEach(levels, id: \.value) { level in
                    PickerRow(selected: level.value == currentLevel, current: level.value == currentLevel, disabled: false, hasMore: false) {
                        Image(systemName: "gauge.with.dots.needle.50percent").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 16)
                    } title: {
                        Text(level.name)
                    } action: {
                        apply(level: level.value)
                    }
                }
            }
        }
    }

    private func column<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) { content() }
                    .padding(.horizontal, 6).padding(.bottom, 8)
            }
        }
    }

    private func apply(level: String?) {
        controller.select(agent: agent, model: model, effort: level)
        close()
    }
}

/// The way to the AI settings at the picker's foot: a gear that lights up under the pointer.
private struct SettingsGlyph: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "gearshape")
                .font(.system(size: 13))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 24, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("对话设置")
        .accessibilityLabel(Text("对话设置"))
    }
}

/// A row of the picker: an icon, a name, a check for what the chat uses now, an arrow when it opens the next column.
private struct PickerRow<Icon: View, Title: View>: View {
    let selected: Bool
    let current: Bool
    let disabled: Bool
    let hasMore: Bool
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let title: () -> Title
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                icon()
                title().font(.system(size: 13))
                Spacer(minLength: 4)
                if current { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.accentColor) }
                if hasMore { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, 8).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? AnyShapeStyle(Color.accentColor.opacity(0.18)) : hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .onHover { hovering = $0 }
    }
}
