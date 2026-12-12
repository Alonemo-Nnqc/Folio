import AppKit
import FolioCore
import SwiftUI

/// Tints of the journal rank capsules (META-30), drawn by `CapsuleLabel`, which darkens the text in light mode
/// and lightens it in dark mode, so one tint reads well on both.
enum JournalBadgeTint {
    /// 中科院 1 区 red, 2 区 orange, 3 区 green, 4 区 grey (system colours: they adapt to dark mode and contrast settings).
    static func cas(_ zone: Int) -> NSColor {
        switch zone {
        case 1: .systemRed
        case 2: .systemOrange
        case 3: .systemGreen
        default: .systemGray
        }
    }

    /// JCR / SSCI quartiles: blue, cyan, teal, grey.
    static func quartile(_ quartile: Int) -> NSColor {
        switch quartile {
        case 1: .systemBlue
        case 2: .systemCyan
        case 3: .systemTeal
        default: .systemGray
        }
    }

    static func color(for kind: JournalMetrics.BadgeKind) -> NSColor {
        switch kind {
        case .cas(let zone): cas(zone)
        case .quartile(let value): quartile(value)
        case .impactFactor: .systemPurple
        case .impactFactor5Year: .systemIndigo
        case .ccf: .systemMint
        case .index: .systemGray
        case .warning: .systemRed
        }
    }

    static let font = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let emphasizedFont = NSFont.systemFont(ofSize: 11, weight: .bold)
}

/// The line of rank capsules under 来源 in the inspector, or a quiet hint when there is nothing to show yet.
struct JournalMetricsRow: View {
    let model: AppModel
    let item: Item
    @State private var hovering = false

    var body: some View {
        if JournalMetrics.journalName(of: item) != nil {
            content
                .padding(.leading, InspectorMetrics.labelWidth + 8)
                .padding(.top, -2)
                .onHover { hovering = $0 }
                .animation(.smooth(duration: 0.2), value: model.snapshot.journalMetrics(for: item))
        }
    }

    @ViewBuilder private var content: some View {
        let coordinator = model.journalMetrics
        if let metrics = model.snapshot.journalMetrics(for: item) {
            let badges = metrics.badges
            if badges.isEmpty {
                hint(String(localized: "easyScholar 未收录该期刊"), symbol: nil, action: nil)
                    .help(String(localized: "按期刊名「\(item.source ?? "")」没有查到分区信息，可核对期刊全称后刷新"))
                    .contextMenu { refreshMenu }
            } else {
                FlowLayout(spacing: 5) {
                    ForEach(badges) { badge in
                        CapsuleText(text: badge.text, tint: JournalBadgeTint.color(for: badge.kind),
                                    font: badge.emphasized ? JournalBadgeTint.emphasizedFont : JournalBadgeTint.font)
                            .help(badge.detail)
                    }
                    refreshButton
                        .opacity(hovering ? 1 : 0)
                }
                .contextMenu {
                    refreshMenu
                    Button("拷贝期刊指标") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(metrics.summary, forType: .string)
                    }
                }
                .transition(.opacity)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(String(localized: "期刊指标：\(metrics.summary)"))
            }
        } else if !coordinator.hasKey {
            hint(String(localized: "设置期刊指标…"), symbol: "chart.bar.xaxis") { JournalMetricsCoordinator.openSettings() }
                .help(String(localized: "填写 easyScholar 密钥后，这里会显示中科院分区、JCR 分区与影响因子"))
        } else if case .invalidKey = coordinator.status.problem {
            hint(String(localized: "easyScholar 密钥无效"), symbol: "exclamationmark.triangle") { JournalMetricsCoordinator.openSettings() }
        } else if coordinator.isPending(item) {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("正在获取期刊指标…")
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
        } else {
            hint(String(localized: "获取期刊指标"), symbol: "arrow.clockwise") { coordinator.refresh(itemIds: [item.id]) }
        }
    }

    private var refreshButton: some View {
        Button {
            model.journalMetrics.refresh(itemIds: [item.id])
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("刷新期刊指标")
    }

    @ViewBuilder private var refreshMenu: some View {
        Button("刷新期刊指标") { model.journalMetrics.refresh(itemIds: [item.id]) }
    }

    /// A light line of text, clickable when it leads somewhere.
    private func hint(_ text: String, symbol: String?, action: (() -> Void)?) -> some View {
        HintLink(text: text, symbol: symbol, action: action)
    }
}

private struct HintLink: View {
    let text: String
    let symbol: String?
    let action: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        let label = HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text).underline(hovering && action != nil)
        }
        .font(.caption)
        .foregroundStyle(hovering && action != nil ? .secondary : .tertiary)
        if let action {
            Button(action: action) { label }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
        } else {
            label
        }
    }
}
