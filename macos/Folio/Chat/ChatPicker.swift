import AppKit
import FolioChat
import FolioTranslate
import SwiftUI

/// Who answers and how (CHAT-03), chosen left to right in three columns: the agent, one of its models (by provider,
/// with each provider's logo), and a thinking level in the agent's own words. Choosing a level, or a model without
/// levels, applies all three and closes the panel.
struct ChatRunPicker: View {
    @Bindable var controller: ChatController
    let session: ChatSession
    let close: () -> Void
    @State private var agent: LocalAgent
    @State private var model: String?
    @State private var filter = ""

    init(controller: ChatController, session: ChatSession, close: @escaping () -> Void) {
        self.controller = controller
        self.session = session
        self.close = close
        _agent = State(initialValue: session.agent)
        _model = State(initialValue: controller.choices(.model)?.current ?? session.conversation.model)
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
                if session.isStarted {
                    Label("对话开始后不能更换智能体", systemImage: "lock").foregroundStyle(.secondary)
                }
                Spacer()
                Button("重新检测") { controller.hub.refreshAgents() }.buttonStyle(.link)
                Button("设置…") { close(); ChatController.openAISettings() }.buttonStyle(.link)
            }
            .font(.system(size: 11.5))
            .padding(.horizontal, 12).frame(height: 32)
        }
        .onAppear { controller.loadAllModels() }
    }

    // MARK: Columns

    private var agentsColumn: some View {
        column("智能体") {
            ForEach(controller.agents, id: \.self) { item in
                let locked = session.isStarted && item != session.agent
                PickerRow(selected: item == agent, current: item == session.agent, disabled: locked, hasMore: true) {
                    AgentLook.image(item).resizable().scaledToFit().frame(width: 18, height: 18)
                } title: {
                    Text(AgentLook.name(item))
                } action: {
                    guard !locked else { return }
                    agent = item
                    model = item == session.agent ? (controller.choices(.model)?.current ?? session.conversation.model) : controller.model.settings.chatModels[item.rawValue]
                    filter = ""
                }
            }
        }
    }

    private var modelsColumn: some View {
        let all = controller.models(of: agent)
        let shown = filter.isEmpty ? all : all.filter { $0.value.localizedCaseInsensitiveContains(filter) || $0.name.localizedCaseInsensitiveContains(filter) }
        let groups = ModelGroup.make(shown)
        let currentModel = agent == session.agent ? (controller.choices(.model)?.current ?? session.conversation.model) : nil
        return column("模型") {
            if all.count > 8 {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.tertiary)
                    TextField("筛选模型", text: $filter).textFieldStyle(.plain)
                }
                .font(.system(size: 12))
                .padding(.horizontal, 8).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.quaternary.opacity(0.6)))
                .padding(.bottom, 4)
            }
            if all.isEmpty {
                if controller.loadingModels.contains(agent) || (agent == session.agent && session.isConnecting) {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("正在读取模型…") }
                        .foregroundStyle(.secondary).font(.system(size: 12)).padding(8)
                }
                modelRow(nil, name: String(localized: "默认模型"), icon: nil, current: agent == session.agent)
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
        let isCurrentModel = agent == session.agent && model == (controller.choices(.model)?.current ?? session.conversation.model)
        let currentLevel = isCurrentModel ? (controller.choices(.effort)?.current ?? session.conversation.effort) : nil
        return column("思考强度") {
            if levels.isEmpty {
                Text(LocalAgent.effort(inModelName: model) != nil ? "模型名已含思考强度" : "这个模型没有可选的思考强度")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(8)
            } else {
                ForEach(levels, id: \.value) { level in
                    PickerRow(selected: level.value == currentLevel, current: level.value == currentLevel, disabled: false, hasMore: false) {
                        Image(systemName: "brain").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 16)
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
