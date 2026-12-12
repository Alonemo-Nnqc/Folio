import SwiftUI

/// The update waiting for the user (UPD-*): a quiet row at the foot of the sidebar, there only while an update is
/// found. No colour: a grey fill, the version in plain words, and one small capsule in the text colour that says what
/// a click does. One click opens the update (or, downloaded already, restarts Folio into it).
struct UpdatePill: View {
    let updater: SoftwareUpdater
    @State private var hovering = false
    @State private var pressed = false

    var body: some View {
        if let update = updater.pendingUpdate {
            Button {
                updater.checkForUpdates(nil)
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: update.isDownloaded ? "arrow.clockwise" : "arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.primary.opacity(0.07)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Folio \(update.version)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                        Text(update.isDownloaded ? String(localized: "已下载") : String(localized: "新版本可用"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(update.isDownloaded ? String(localized: "重启") : String(localized: "更新"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(nsColor: .textBackgroundColor))
                        .padding(.horizontal, 10)
                        .frame(height: 20)
                        .background(Capsule().fill(Color.primary.opacity(pressed ? 0.7 : 0.85)))
                }
                .padding(.leading, 7)
                .padding(.trailing, 7)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .fill(Color.primary.opacity(pressed ? 0.09 : hovering ? 0.07 : 0.045)))
                .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in pressed = true }.onEnded { _ in pressed = false })
            .animation(.easeOut(duration: 0.12), value: hovering)
            .help(update.isDownloaded ? String(localized: "Folio \(update.version) 已下载，点按重新启动并安装")
                                      : String(localized: "Folio \(update.version) 可供更新，点按查看更新内容"))
            .accessibilityIdentifier("updateButton")
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// The same button in a window whose sidebar does not show it — the library's is hidden, or the window is a reader's or a
/// document's: a small card at the window's lower left, over the content, with a × that puts it away for this version.
@MainActor
final class UpdateCorner {
    private let host: NSHostingView<UpdateCard>
    private var observer: ObservationLoop?
    private var sidebar: NSKeyValueObservation?

    /// `librarySidebar`: the pane that has an `UpdatePill` of its own while it is open.
    init?(in window: NSWindow, librarySidebar: NSSplitViewItem? = nil) {
        guard let parent = window.contentView?.superview else { return nil }
        let updater = AppDelegate.shared.updater!
        host = NSHostingView(rootView: UpdateCard(updater: updater))
        host.translatesAutoresizingMaskIntoConstraints = false
        host.sizingOptions = [.intrinsicContentSize]
        host.safeAreaRegions = []
        parent.addSubview(host, positioned: .above, relativeTo: window.contentView)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: 10 - UpdateCard.margin),
            host.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: UpdateCard.margin - 10),
        ])
        let update = { [weak self, weak librarySidebar] in
            let inSidebar = librarySidebar.map { !$0.isCollapsed } ?? false
            self?.host.isHidden = inSidebar || updater.pendingUpdate == nil || updater.pendingUpdate?.version == updater.dismissedCard
        }
        observer = ObservationLoop(update)
        sidebar = librarySidebar?.observe(\.isCollapsed, options: [.new]) { _, _ in MainActor.assumeIsolated(update) }
    }
}

struct UpdateCard: View {
    /// Room around the card for its shadow and its ×.
    static let margin: CGFloat = 12
    let updater: SoftwareUpdater
    @State private var hovering = false

    var body: some View {
        if let update = updater.pendingUpdate {
            UpdatePill(updater: updater)
                .fixedSize()
                .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Color(nsColor: .windowBackgroundColor).opacity(0.8)))
                .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(.regularMaterial))
                .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                .overlay(alignment: .topTrailing) {
                    if hovering {
                        Button { updater.dismissedCard = update.version } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color(white: 0.45))
                        }
                        .buttonStyle(.plain)
                        .help("关闭")
                        .offset(x: 6, y: -6)
                    }
                }
                .padding(Self.margin)
                .onHover { hovering = $0 }
        }
    }
}
