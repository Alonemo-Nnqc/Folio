import AppKit
import FolioChat
import SwiftUI
import UniformTypeIdentifiers

/// 设置 ▸ 智能体 ▸ 技能 (CHAT-19): one row and one switch for each pack — Folio's reading skills, and what the user added
/// from a repository or a folder. The skills in a pack, each with its own switch, are in a sheet.
struct SkillSettingsSection: View {
    @Bindable var settings: AppSettings
    @State private var packs: [(pack: SkillPack, skills: [ChatSkillLibrary.OwnSkill])] = []
    @State private var shown: ShownPack?
    @State private var adding = false
    @State private var removing: SkillPack?

    var body: some View {
        Section {
            row(title: Text("Folio 阅读技能"), detail: Text("精读讲解、框架图导览、公式推导等"), ids: ReadingSkills.all.map(\.id), shows: .builtIn)
            ForEach(packs, id: \.pack.id) { pack, skills in
                row(title: Text(verbatim: pack.title),
                    detail: skills.count == 1 ? Text(verbatim: skills[0].description) : Text(verbatim: skills.map(\.name).joined(separator: String(localized: "、"))),
                    ids: skills.map(\.id), shows: .own(pack.id))
                    .contextMenu {
                        Button("移除…") { removing = pack }
                    }
            }
            HStack {
                Text("添加自己的技能").foregroundStyle(.secondary)
                Spacer()
                Button("添加…") { adding = true }
            }
        } header: {
            Text("技能")
        } footer: {
            Text("技能教智能体怎样完成一类任务，Folio 对话中的所有智能体都能用。智能体会在合适的时候自己使用，也可以在对话中输入 / 选择。改动从新对话起生效")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onAppear(perform: read)
        .task {
            switch UserDefaults.standard.string(forKey: "FolioPreviewSkills") {
            case "add": adding = true
            case "folio": shown = .builtIn
            case "first": shown = packs.first.map { .own($0.pack.id) }
            default: break
            }
        }
        .sheet(item: $shown, onDismiss: read) { shown in
            SkillPackSheet(settings: settings, shown: shown, remove: { pack in
                self.shown = nil
                removing = pack
            })
        }
        .sheet(isPresented: $adding, onDismiss: read) { AddSkillsSheet(settings: settings) }
        .confirmationDialog(Text("移除“\(removing?.title ?? "")”？"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { pack in
            Button("移除", role: .destructive) {
                try? ChatSkillLibrary.remove(pack, in: ChatSettingsSection.skillsFolder)
                settings.setSkills(pack.skills, on: true)
                read()
            }
            Button("取消", role: .cancel) {}
        } message: { pack in
            Text("其中的 \(pack.skills.count) 个技能会从 Folio 中删除。原来的仓库或文件夹不受影响")
        }
    }

    private func read() { packs = ChatSkillLibrary.packs(in: ChatSettingsSection.skillsFolder) }

    private func row(title: Text, detail: Text, ids: [String], shows: ShownPack) -> some View {
        let on = ids.filter { !settings.disabledChatSkills.contains($0) }.count
        return LabeledContent {
            HStack(spacing: 10) {
                // Nothing to count in a single skill.
                if ids.count > 1 {
                    Text(on == ids.count || on == 0 ? String(localized: "\(ids.count) 个") : String(localized: "\(on)/\(ids.count) 个")).foregroundStyle(.secondary).monospacedDigit()
                }
                Button { shown = shows } label: { Image(systemName: "info.circle").font(.system(size: 15)) }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("查看其中的技能")
                Toggle(isOn: Binding { on > 0 } set: { settings.setSkills(ids, on: $0) }) { title }
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
        } label: {
            RowLabel {
                title.lineLimit(1)
                detail.font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
        }
    }
}

enum ShownPack: Identifiable, Hashable {
    case builtIn, own(String)
    var id: Self { self }
}

extension AppSettings {
    /// On: the skills go to the agents (and their quick actions show).
    func setSkills(_ ids: [String], on: Bool) {
        let off = on ? disabledChatSkills.subtracting(ids) : disabledChatSkills.union(ids)
        chatDisabledSkills = off.sorted().joined(separator: ",")
    }
}

/// The skills of one pack.
private struct SkillPackSheet: View {
    @Bindable var settings: AppSettings
    let shown: ShownPack
    let remove: (SkillPack) -> Void
    @State private var own: (pack: SkillPack, skills: [ChatSkillLibrary.OwnSkill])?
    @State private var update = Update.idle
    @State private var updating: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    private enum Update: Equatable { case idle, running, done(String), failed(String) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 3) {
                if let pack = own?.pack {
                    Text(verbatim: pack.title).font(.headline)
                    if let link = pack.link.flatMap({ try? SkillRepository.Link($0) }), let url = URL(string: link.home) {
                        Link(destination: url) { Text(verbatim: "\(link.host)/\(link.name)").font(.subheadline) }
                    } else {
                        Text("从这台 Mac 添加").font(.subheadline).foregroundStyle(.secondary)
                    }
                } else if shown == .builtIn {
                    Text("Folio 阅读技能").font(.headline)
                    Text("关掉的技能不再交给智能体，也不出现在快捷动作里").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 18).padding(.bottom, 4)
            Form {
                Section {
                    if shown == .builtIn {
                        ForEach(ReadingSkills.all) { skill in
                            toggle(skill.id, title: Text(verbatim: ChatLabels.action(skill)), detail: ChatLabels.hint(skill))
                        }
                    } else {
                        ForEach(own?.skills ?? []) { toggle($0.id, title: Text(verbatim: $0.name), detail: $0.description) }
                    }
                }
            }
            .settingsForm()
            HStack(spacing: 10) {
                if let pack = own?.pack {
                    Button("移除…") { remove(pack) }
                    if pack.link != nil {
                        Button("更新") { refresh(pack) }.disabled(update == .running).help("从仓库重新获取这些技能")
                    } else if let folder = own?.skills.first?.folder {
                        Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    }
                    switch update {
                    case .idle: EmptyView()
                    case .running: ProgressView().controlSize(.small)
                    case .done(let text): Text(verbatim: text).foregroundStyle(.secondary).lineLimit(1)
                    case .failed(let text): Text(verbatim: text).foregroundStyle(.red).lineLimit(2)
                    }
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .font(.callout)
            .padding(.horizontal, 20).padding(.vertical, 14)
            .overlay(alignment: .top) { SettingsPalette.line.frame(height: 1) }
        }
        .frame(width: 520, height: height)
        .settingsSheet()
        .onAppear(perform: read)
        .onDisappear { updating?.cancel() }
    }

    private var height: CGFloat { shown == .builtIn ? 560 : min(560, max(280, 190 + CGFloat(own?.skills.count ?? 0) * 52)) }

    private func read() {
        guard case .own(let id) = shown else { return }
        own = ChatSkillLibrary.packs(in: ChatSettingsSection.skillsFolder).first { $0.pack.id == id }
    }

    private func toggle(_ id: String, title: Text, detail: String) -> some View {
        Toggle(isOn: Binding { !settings.disabledChatSkills.contains(id) } set: { settings.setSkills([id], on: $0) }) {
            VStack(alignment: .leading, spacing: 2) {
                title
                if !detail.isEmpty { Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).help(detail) }
            }
        }
        .toggleStyle(SettingsToggleStyle())
    }

    private func refresh(_ pack: SkillPack) {
        guard let link = pack.link else { return }
        update = .running
        updating = Task {
            do {
                let checkout = try await SkillRepository.fetch(link)
                defer { checkout.discard() }
                let changed = try ChatSkillLibrary.update(pack, from: checkout, in: ChatSettingsSection.skillsFolder)
                read()
                update = .done(changed.isEmpty ? String(localized: "已是最新") : String(localized: "已更新 \(changed.joined(separator: String(localized: "、")))"))
            } catch {
                update = .failed(error.localizedDescription)
            }
        }
    }
}

/// Adds skills: a repository's address (the skills in it are then shown to choose from), or a folder on this Mac.
private struct AddSkillsSheet: View {
    let settings: AppSettings
    @State private var address = UserDefaults.standard.string(forKey: "FolioPreviewSkillLink") ?? ""
    @State private var checkout: SkillRepository.Checkout?
    @State private var chosen: Set<String> = []
    @State private var already: Set<String> = []
    @State private var problem: String?
    @State private var searching: Task<Void, Never>?
    @State private var dropping = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let checkout { choose(checkout) } else { ask }
        }
        .frame(width: 520)
        .settingsSheet()
        .onDisappear {
            searching?.cancel()
            checkout?.discard()
        }
        .onAppear {
            focused = true
            if UserDefaults.standard.string(forKey: "FolioPreviewSkillLink") != nil { find() }
        }
    }

    // MARK: Where from

    private var ask: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("添加技能").font(.headline)
            VStack(alignment: .leading, spacing: 7) {
                Text("从仓库")
                HStack(spacing: 8) {
                    TextField("", text: $address, prompt: Text(verbatim: "github.com/owner/repo"))
                        .focused($focused).settingsField(width: searching == nil ? 480 : 452)
                        .accessibilityLabel(Text("仓库链接"))
                        .disabled(searching != nil).onSubmit(find)
                        .onChange(of: address) { problem = nil }
                    if searching != nil { ProgressView().controlSize(.small) }
                }
                if let problem {
                    Text(verbatim: problem).font(.subheadline).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                } else if searching != nil {
                    Text("正在下载仓库…").font(.subheadline).foregroundStyle(.secondary)
} else {
                    Text("粘贴 GitHub、GitLab 等仓库的链接，也可以是其中某个技能文件夹的链接").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("从这台 Mac")
                HStack(spacing: 12) {
                    Text("把含有 SKILL.md 的文件夹拖到这里，或者放着几个这种文件夹的文件夹").font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("选择文件夹…", action: chooseFolder)
                }
                .padding(.horizontal, 14).padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Color.primary.opacity(dropping ? 0.09 : 0.04)))
                .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Color.primary.opacity(dropping ? 0.35 : 0.12), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .dropDestination(for: URL.self) { urls, _ in add(folders: urls) } isTargeted: { dropping = $0 }
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("查找技能", action: find).keyboardShortcut(.defaultAction)
                    .disabled(searching != nil || address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
    }

    private func find() {
        guard searching == nil, !address.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        problem = nil
        searching = Task {
            defer { searching = nil }
            do {
                let found = try await SkillRepository.fetch(address)
                guard !Task.isCancelled else { return found.discard() }
                already = Set(ChatSkillLibrary.list(in: ChatSettingsSection.skillsFolder).map(\.id))
                // A few are meant as a whole; from a large collection the user picks.
                chosen = found.skills.count <= 5 ? Set(found.skills.map(\.id)) : []
                checkout = found
            } catch is CancellationError {
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "添加")
        panel.message = String(localized: "选择技能文件夹（含 SKILL.md），或放着几个技能的文件夹")
        if panel.runModal() == .OK { _ = add(folders: panel.urls) }
    }

    private func add(folders: [URL]) -> Bool {
        problem = nil
        for url in folders {
            do { settings.setSkills(try ChatSkillLibrary.add(folder: url, into: ChatSettingsSection.skillsFolder).skills, on: true) } catch { problem = error.localizedDescription }
        }
        if problem == nil { dismiss() }
        return problem == nil
    }

    // MARK: Which ones

    private func choose(_ checkout: SkillRepository.Checkout) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: checkout.link.title).font(.headline)
                    Text("找到 \(checkout.skills.count) 个技能").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if checkout.skills.count > 1 {
                    Button(chosen.count == checkout.skills.count ? "全不选" : "全选") {
                        chosen = chosen.count == checkout.skills.count ? [] : Set(checkout.skills.map(\.id))
                    }
                    .buttonStyle(.link)
                }
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(checkout.skills) { skill in
                        if skill.id != checkout.skills.first?.id { Divider().padding(.leading, 38) }
                        FoundSkillRow(skill: skill, isThere: already.contains(skill.id), isOn: chosen.contains(skill.id)) {
                            chosen.formSymmetricDifference([skill.id])
                        }
                    }
                }
            }
            .frame(height: min(340, CGFloat(checkout.skills.count) * 62))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .background(SettingsCard())
            if let problem {
                Text(verbatim: problem).font(.subheadline).foregroundStyle(.red)
            } else {
                Text(checkout.skills.contains { chosen.contains($0.id) && $0.hasPrograms }
                     ? "所选技能带有程序，智能体可能会运行它们。只添加你信任的来源" : "智能体会按技能的说明行事。只添加你信任的来源")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            HStack {
                Button("返回") {
                    checkout.discard()
                    self.checkout = nil
                    problem = nil
                }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(chosen.isEmpty ? "添加" : "添加 \(chosen.count) 个") { add(from: checkout) }
                    .keyboardShortcut(.defaultAction).disabled(chosen.isEmpty)
            }
            .padding(.top, 4)
        }
        .padding(20)
    }

    private func add(from checkout: SkillRepository.Checkout) {
        do {
            let found = checkout.skills.filter { chosen.contains($0.id) }
            try ChatSkillLibrary.add(found, from: checkout, into: ChatSettingsSection.skillsFolder)
            settings.setSkills(found.map(\.id), on: true)
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}

private struct FoundSkillRow: View {
    let skill: SkillRepository.Found
    let isThere: Bool
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .top, spacing: 10) {
                // The row is the button; the box only shows its state.
                Toggle(isOn: .constant(isOn)) { EmptyView() }.toggleStyle(.checkbox).labelsHidden().padding(.top, 1)
                    .allowsHitTesting(false).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: skill.name).lineLimit(1)
                        if isThere { remark("已添加，将替换") }
                        if skill.hasPrograms { remark("含程序") }
                    }
                    if !skill.description.isEmpty {
                        Text(verbatim: skill.description).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).help(skill.description)
                    }
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// (Not called `tag`: with a literal that is SwiftUI's own `tag`, and the row would hold itself without end.)
    private func remark(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(.quaternary))
    }
}
