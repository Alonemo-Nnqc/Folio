import FolioCore
import FolioMetadata
import SwiftUI

/// "查找参考文献与相关论文…": what a paper cites and what is related to it, from OpenAlex, to be saved with their free PDFs
/// (REF-06/07). Nothing is ticked at first, as in the browser extension.
struct FindLinkedSheet: View {
    let model: AppModel
    let itemId: String
    @Environment(\.sheetDismiss) private var dismiss
    @State private var phase = Phase.loading
    @State private var kind = RelationKind.reference
    @State private var query = ""
    @State private var picked: [RelationKind: Set<String>] = [:]
    /// Papers of the library among the works, by work id.
    @State private var known: [String: String] = [:]
    @State private var groupId: String?
    @State private var saving = false
    @State private var error: String?

    private enum Phase { case loading, found(CitationNetwork), notFound, offline }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("查找参考文献与相关论文").font(.headline)
                Text(model.snapshot.items[itemId]?.title ?? "").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            content.frame(height: 420)
            footer
        }
        .padding(20)
        .frame(width: 680)
        .task { await load() }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            VStack(spacing: 10) {
                ProgressView()
                Text("正在查找…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .notFound:
            ContentUnavailableView("没有找到这篇论文的引用信息", systemImage: "questionmark.circle", description: Text("OpenAlex 中没有收录它，可以改为手动添加参考文献 PDF。"))
        case .offline:
            ContentUnavailableView {
                Label("网络不可用", systemImage: "wifi.slash")
            } actions: {
                Button("重试") { Task { await load() } }
            }
        case .found(let network):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Picker("类型", selection: $kind) {
                        Text("参考文献（\(network.references.count)）").tag(RelationKind.reference)
                        Text("相关论文（\(network.related.count)）").tag(RelationKind.related)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    SheetSearchField(prompt: "筛选", text: $query)
                }
                let shown = shown(network)
                let free = Set(shown.filter { !isLinked($0) }.map(\.id)), withPDF = Set(shown.filter { !isLinked($0) && !$0.pdfs.isEmpty }.map(\.id))
                let chosen = picked[kind, default: []], all = !free.isEmpty && free.isSubset(of: chosen)
                CheckList(rows: shown, empty: query.isEmpty ? String(localized: "没有列出论文") : String(localized: "没有找到结果")) { work in
                    CheckRow(isOn: chosen.contains(work.id), title: work.metadata.title, detail: Self.detail(work.metadata),
                             mark: mark(work), enabled: !isLinked(work)) {
                        if picked[kind, default: []].remove(work.id) == nil { picked[kind, default: []].insert(work.id) }
                    }
                }
                .id(kind)
                HStack(spacing: 14) {
                    Text("其中 \(withPDF.count) 篇有免费 PDF").foregroundStyle(.secondary)
                    Spacer()
                    Button("选有免费 PDF 的") { picked[kind, default: []].formUnion(withPDF) }
                        .disabled(withPDF.isSubset(of: chosen))
                    Button(all ? String(localized: "全不选") : String(localized: "全选")) {
                        if all { picked[kind, default: []].subtract(free) } else { picked[kind, default: []].formUnion(free) }
                    }
                    .disabled(free.isEmpty)
                }
                .buttonStyle(.link)
                .font(.callout)
                .padding(.horizontal, 2)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if case .found = phase {
                Picker("添加到", selection: $groupId) {
                    Text("未分组").tag(String?.none)
                    ForEach(model.groupsForMenus, id: \.group.id) { entry in
                        Text(String(repeating: "    ", count: entry.depth) + entry.group.name).tag(String?.some(entry.group.id))
                    }
                }
                .fixedSize()
                .help("放进所选分组下的「参考文献」子分组")
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red).lineLimit(2) }
            Spacer()
            if saving { ProgressView().controlSize(.small) }
            Button("取消", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(count == 0 ? String(localized: "添加") : String(localized: "添加 \(count) 篇"), action: save)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.flatProminent)
                .disabled(count == 0 || saving)
        }
    }

    private var count: Int { picked.values.reduce(0) { $0 + $1.count } }

    private func shown(_ network: CitationNetwork) -> [LinkedWork] {
        let works = kind == .reference ? network.references : network.related
        // What is linked already comes last.
        let list = works.filter { !isLinked($0) } + works.filter(isLinked)
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return list }
        return list.filter { work in
            let text = (work.metadata.title + " " + Self.detail(work.metadata)).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    private func isLinked(_ work: LinkedWork) -> Bool {
        guard let id = known[work.id] else { return false }
        return id == itemId || model.snapshot.linked(itemId, as: kind).contains(id)
    }

    private func mark(_ work: LinkedWork) -> StatusDot? {
        if isLinked(work) { return StatusDot(text: String(localized: "已关联"), tone: .neutral) }
        if known[work.id] != nil { return StatusDot(text: String(localized: "已在文献库"), tone: .info) }
        return work.pdfs.isEmpty ? nil : StatusDot(text: String(localized: "免费 PDF"), tone: .positive)
    }

    static func detail(_ metadata: Metadata) -> String {
        [AuthorFormatter.listDisplay(metadata.authors), metadata.year.map(String.init) ?? "", metadata.source ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func load() async {
        guard let item = model.snapshot.items[itemId] else { return dismiss() }
        phase = .loading
        // Where the paper is filed, when no group is shown.
        let own = model.snapshot.itemGroups[itemId] ?? []
        groupId = model.sidebarSelection.groupId ?? model.snapshot.groupsInOrder.first { own.contains($0.group.id) }?.group.id
        switch await model.linkedPapers.network(of: item.metadata) {
        case .found(let network):
            known = await model.linkedPapers.known(network.references + network.related)
            if network.references.isEmpty, !network.related.isEmpty { kind = .related }
            phase = .found(network)
        case .notFound: phase = .notFound
        case .networkError: phase = .offline
        }
    }

    private func save() {
        guard case .found(let network) = phase, count > 0 else { return }
        saving = true
        error = nil
        let references = network.references.filter { picked[.reference, default: []].contains($0.id) }
        let related = network.related.filter { picked[.related, default: []].contains($0.id) }
        Task {
            do {
                _ = try await model.linkedPapers.save(references: references, related: related, for: itemId, inGroup: groupId)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            saving = false
        }
    }
}
