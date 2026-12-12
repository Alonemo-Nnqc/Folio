import FolioCore
import SwiftUI

/// Right column: information, annotations or the note of the selected item (INSP-01…05, NOTE-01).
struct InspectorView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if !model.inspectorTabsInToolbar && !model.settings.inspectorFloating {
                Picker("检查器", selection: $model.inspectorTab) {
                    ForEach(InspectorTab.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .accessibilityIdentifier("inspectorTabs")
            } else {
                Color.clear.frame(height: 6)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // Floating, it is over the toolbar, not under it.
        .ignoresSafeArea(edges: model.settings.inspectorFloating ? .top : [])
    }

    @ViewBuilder
    private var content: some View {
        if model.inspectorTab == .chat {
            // The library's chat does not follow the selection: it offers it (CHAT-17).
            LibraryChatPane(controller: LibraryChat.controller(for: model))
        } else if model.multiSelectMode, model.selectedItemIDs.isEmpty {
            ContentUnavailableView {
                Label("多选", systemImage: "checklist")
            } description: {
                Text("单击条目选择，按 Esc 退出")
            } actions: {
                Button("全选") { model.selectedItemIDs = Set(model.rows) }
            }
        } else if model.multiSelectMode || model.selectedItemIDs.count > 1, !model.selectedItemIDs.isEmpty, model.selectedFileIDs.isEmpty {
            MultiSelectionInspector(model: model)
        } else if model.inspectorTab == .metadata, let file = model.inspectedMarkdownFile {
            MarkdownFileInspector(model: model, file: file)
                .id(file.id)
        } else if let item = model.inspectedItem {
            switch model.inspectorTab {
            case .metadata:
                if item.kind == .standalone {
                    StandaloneFileInspector(model: model, item: item)
                } else {
                    MetadataInspector(model: model, item: item)
                        .id(item.id)
                }
            case .annotations:
                AnnotationsInspector(model: model, item: item)
                    .id(item.id)
            case .notes:
                ItemDocumentsPanel(model: model, itemId: item.id, focusRequest: model.noteFocusRequest)
                    .id(item.id)
            case .chat:
                EmptyView()  // Shown above, whatever is selected.
            }
        } else if model.selectionCount > 1 {
            ContentUnavailableView("已选择 \(model.selectionCount) 项", systemImage: "square.stack.3d.up")
        } else {
            ContentUnavailableView("未选择条目", systemImage: "doc.text.magnifyingglass")
        }
    }
}

/// A labelled text field that keeps a local draft and saves on Return or focus loss.
enum InspectorMetrics {
    /// The labels' column: wide enough for "会议/论文集" and "Proceedings" on one line.
    static let labelWidth: CGFloat = 72
}

struct EditableField: View {
    let label: String
    let value: String?
    var placeholder = "—"
    var monospaced = false
    var link: URL?
    let onCommit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: InspectorMetrics.labelWidth, alignment: .leading)
            TextField(placeholder, text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .fontDesign(monospaced ? .monospaced : .default)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
            if let link {
                Button {
                    NSWorkspace.shared.open(link)
                } label: {
                    Image(systemName: "arrow.up.forward.square")
                }
                .buttonStyle(.borderless)
                .help("在浏览器中打开")
            }
        }
        .font(.callout)
        .onAppear { draft = value ?? "" }
        .onChange(of: value) { _, newValue in if !focused { draft = newValue ?? "" } }
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != (value ?? "") { onCommit(trimmed) }
    }
}

struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
