import AppKit
import FolioAgent
import SwiftUI

/// 设置 ▸ 智能体 ▸ 记忆与规则: what every agent in Folio shares (AgentMemory), written here and by the agents. The pane
/// shows how much there is and what was last in it; the texts themselves are written in a sheet, as Markdown.
struct AgentMemorySection: View {
    @Bindable var settings: AppSettings
    @State private var store = AgentMemoryStore()
    @State private var editing: AgentMemory.Document?

    var body: some View {
        Section {
            row(.rules, detail: "希望所有智能体始终遵守的要求")
            row(.memory, detail: "关于你的长期信息，如研究方向、阅读偏好")
            Toggle(isOn: $settings.agentMemoryUpdates) {
                SettingLabel("允许智能体更新", "对话中让它“记住”或“忘掉”某件事时，智能体会修改这里；关闭后只能读取")
            }
        } header: {
            Text("记忆与规则")
        } footer: {
            Text("Folio 对话中的所有智能体共用这一份，换一个智能体或新开一个对话都有效；正在进行的对话从下一条消息起生效")
                .font(.callout).foregroundStyle(.secondary)
        }
        .task { await store.follow() }
        .task { if let name = UserDefaults.standard.string(forKey: "FolioPreviewMemory") { editing = .init(rawValue: name) } }
        .sheet(item: $editing) { AgentMemorySheet(store: store, document: $0) }
    }

    private func row(_ document: AgentMemory.Document, detail: LocalizedStringKey) -> some View {
        let entries = AgentMemory.entries(of: store.text(document))
        return LabeledContent {
            HStack(spacing: 10) {
                if !entries.isEmpty { Text("\(entries.count) 条").foregroundStyle(.secondary).monospacedDigit() }
                Button(entries.isEmpty ? "添加…" : "编辑…") { editing = document }
            }
        } label: {
            RowLabel {
                Text(document.title)
                // The latest is the last one: agents add at the end.
                Group {
                    if let last = entries.last { Text(verbatim: last) } else { Text(detail) }
                }
                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
        }
    }
}

extension AgentMemory.Document: @retroactive Identifiable {
    public var id: String { rawValue }
    var title: LocalizedStringKey { self == .rules ? "规则" : "记忆" }
}

extension Notification.Name {
    /// The rules or the memory were changed by an agent or another program; `object` is the document's raw value.
    static let folioAgentMemoryDidChange = Notification.Name("FolioAgentMemoryDidChange")
}

/// The rules and the memory as they are in their files: changes are written at once, and an agent's changes show up.
@Observable
final class AgentMemoryStore {
    let memory = AgentMemory.standard()
    /// As in the file when it was last read or written here.
    private var shown: [AgentMemory.Document: String] = [:]
    var problem: String?

    init() { read() }

    func text(_ document: AgentMemory.Document) -> String { shown[document] ?? "" }

    func read() {
        for document in AgentMemory.Document.allCases {
            let text = memory.text(document)
            if text != shown[document] { show(text, document) }
        }
    }

    /// An agent may write them at any time.
    func follow() async {
        while !Task.isCancelled {
            read()
            try? await Task.sleep(for: .seconds(1))
        }
    }

    func save(_ text: String, to document: AgentMemory.Document) {
        do {
            // What an agent added meanwhile is kept: the editor is told when that makes it another text.
            let saved = try memory.save(text, shown: self.text(document), to: document)
            if saved == text { shown[document] = saved } else { show(saved, document) }
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private func show(_ text: String, _ document: AgentMemory.Document) {
        shown[document] = text
        NotificationCenter.default.post(name: .folioAgentMemoryDidChange, object: document.rawValue)
    }
}

/// One of the two texts in Folio's own Markdown editor, saved as it is written.
private struct AgentMemorySheet: View {
    let store: AgentMemoryStore
    @State var document: AgentMemory.Document
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 14) {
                        ForEach(AgentMemory.Document.allCases) { one in
                            Button { document = one } label: {
                                Text(one.title).font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(one == document ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary)).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).accessibilityAddTraits(one == document ? .isSelected : [])
                        }
                    }
                    Text(document == .rules ? "所有智能体在每次回答时都会遵守" : "智能体会在需要时用到，也会在对话中自己补充")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: reveal) { Label("在 Finder 中显示", systemImage: "folder") }
            }
            .padding(.horizontal, 24).padding(.vertical, 16)

            AgentMemoryEditor(store: store, document: document).id(document)
                .overlay(alignment: .top) { SettingsPalette.line.frame(height: 1) }
                .overlay(alignment: .bottom) { SettingsPalette.line.frame(height: 1) }

            HStack(spacing: 12) {
                Group {
                    if let problem = store.problem {
                        Text(problem).foregroundStyle(.red)
                    } else if store.text(document).utf8.count > document.byteLimit {
                        Text("内容过长，对话开头只带上前面的部分").foregroundStyle(.orange)
                    } else {
                        Text("支持 Markdown，输入 / 插入标题、列表等；修改自动保存").foregroundStyle(.tertiary)
                    }
                }
                .font(.subheadline).lineLimit(1)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24).padding(.vertical, 14)
        }
        .frame(width: 640, height: 560)
        .background { SheetGround() }.background { SettingsPalette.page.ignoresSafeArea() }
        .onExitCommand { dismiss() }
    }

    private func reveal() {
        let memory = store.memory
        try? FileManager.default.createDirectory(at: memory.folder, withIntermediateDirectories: true)
        let file = memory.file(document)
        NSWorkspace.shared.activateFileViewerSelecting([FileManager.default.fileExists(atPath: file.path) ? file : memory.folder])
    }
}

private struct AgentMemoryEditor: NSViewRepresentable {
    let store: AgentMemoryStore
    let document: AgentMemory.Document

    func makeCoordinator() -> MarkdownEditorController {
        let controller = MarkdownEditorController(placeholder: document == .rules
            ? String(localized: "例如：\n先用一句话说结论，再展开\n专业术语第一次出现时附上英文") : String(localized: "例如：\n研究方向是医学图像分割，熟悉 Transformer\n习惯先看图表，再看公式"))
        // Always at its own size, whatever the documents and panels are zoomed to.
        controller.followsZoom = false
        controller.textView.horizontalInset = 19
        controller.textView.verticalInset = 20
        controller.textView.setAccessibilityIdentifier("agentMemoryEditor")
        controller.textView.setAccessibilityLabel(document == .rules ? String(localized: "规则") : String(localized: "记忆"))
        return controller
    }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let store = store, document = document
        context.coordinator.load(MarkdownSource(key: document.rawValue, load: { store.text(document) }, save: { store.save($0, to: document) },
                                                notification: .folioAgentMemoryDidChange))
        context.coordinator.focus(request: 1)
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: MarkdownEditorController) { coordinator.saveNow() }
}
