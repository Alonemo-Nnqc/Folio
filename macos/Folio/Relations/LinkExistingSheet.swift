import FolioCore
import SwiftUI

/// "从文献库选择…": papers of the library noted as another's references, or as related to it (REF-04).
struct LinkExistingSheet: View {
    let model: AppModel
    let itemId: String
    @Environment(\.sheetDismiss) private var dismiss
    @State private var kind = RelationKind.reference
    @State private var query = ""
    @State private var picked: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("从文献库选择").font(.headline)
                Text(model.snapshot.items[itemId]?.title ?? "").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(spacing: 12) {
                Picker("关联为", selection: $kind) {
                    ForEach(RelationKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                SheetSearchField(prompt: "搜索标题、作者或年份", text: $query)
                    .accessibilityIdentifier("linkSearchField")
            }
            CheckList(rows: candidates, empty: query.isEmpty ? String(localized: "没有可关联的论文") : String(localized: "没有找到结果")) { paper in
                CheckRow(isOn: picked.contains(paper.id), title: paper.title, detail: Self.detail(paper)) {
                    if picked.remove(paper.id) == nil { picked.insert(paper.id) }
                }
            }
            .frame(height: 340)
            HStack {
                if !picked.isEmpty { Text("已选 \(picked.count) 篇").font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("关联", action: link)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.flatProminent)
                    .disabled(picked.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 600)
        .onChange(of: kind) { picked.subtract(linked) }
    }

    private var linked: Set<String> { Set(model.snapshot.linked(itemId, as: kind)) }

    /// Newest first; what is linked already is left out.
    private var candidates: [Item] {
        let snapshot = model.snapshot, linked = linked
        let words = query.lowercased().split(separator: " ")
        return snapshot.items.values.filter { item in
            guard !item.isTrashed, item.id != itemId, !linked.contains(item.id), snapshot.tracksReading(item) else { return false }
            guard !words.isEmpty else { return true }
            let text = "\(item.title) \(item.authors.map { "\($0.given ?? "") \($0.family)" }.joined(separator: " ")) \(item.year.map(String.init) ?? "") \(item.source ?? "")".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        .sorted { ($0.dateAdded, $0.id) > ($1.dateAdded, $1.id) }
    }

    static func detail(_ item: Item) -> String {
        [AuthorFormatter.listDisplay(item.authors), item.year.map(String.init) ?? "", item.source ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func link() {
        model.perform {
            let added = try model.library.link(itemId, to: Array(picked), as: kind)
            model.expandRequest = .init(itemId: itemId, kind: kind)
            model.toasts.show(String(localized: "已关联 \(added.count) 篇论文"), systemImage: kind.symbol)
        }
        dismiss()
    }
}

/// Papers to tick, on a card.
struct CheckList<Row: Identifiable, Content: View>: View {
    let rows: [Row]
    let empty: String
    @ViewBuilder let content: (Row) -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Group {
            if rows.isEmpty {
                ContentUnavailableView(empty, systemImage: "doc.text.magnifyingglass")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            content(row)
                            if row.id != rows.last?.id { Rectangle().fill(SettingsPalette.line).frame(height: 1).padding(.leading, 38) }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(shape)
        .background { SettingsCard() }
    }
}

/// A paper to tick: the whole row is the target.
struct CheckRow: View {
    let isOn: Bool
    let title: String
    let detail: String
    var mark: StatusDot?
    var enabled = true
    let toggle: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 10) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .opacity(enabled ? 1 : 0)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).lineLimit(2)
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 12)
                mark?.font(.caption).fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .opacity(enabled ? 1 : 0.6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .background { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(hovered && enabled ? 0.05 : 0)).padding(.horizontal, 4) }
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A field to look for something in a sheet: the sheet's own field, after a magnifying glass.
struct SheetSearchField: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain).labelsHidden().focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除")
            }
        }
        .padding(.horizontal, 8).frame(height: 26)
        .background(shape.fill(SettingsPalette.well))
        .overlay(shape.strokeBorder(focused ? Color.accentColor.opacity(0.8) : SettingsPalette.wellEdge, lineWidth: focused ? 1.5 : 1))
    }
}
