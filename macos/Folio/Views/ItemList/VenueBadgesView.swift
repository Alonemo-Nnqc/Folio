import AppKit
import FolioCore

/// The 出版物 column: where the paper appeared ("CVPR", "TPAMI") as plain text, like any other column, followed by its
/// ranks (CCF class, 中科院 zone, JCR quartile, impact factor) in a lighter grey. The inspector shows the ranks in
/// colour; here a column of coloured capsules would outshout the titles. Ranks that do not fit are left out from the
/// end; the venue itself is always shown, truncated if it must be.
final class VenueBadgesView: NSView {
    private struct Badge {
        var text: String
        var color: NSColor
        var font: NSFont
    }

    private static let separator = " · "
    private static let venueFont = ItemListMetrics.bodyFont
    private static let rankFont = NSFont.systemFont(ofSize: 12)

    private var badges: [Badge] = []

    override var isFlipped: Bool { true }

    // Redrawn when its content changes, or when a new width cuts it differently, not at every resize: a pane sliding
    // beside the list resizes every cell of the list at every frame.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layerContentsPlacement = .topLeft
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override func setFrameSize(_ newSize: NSSize) {
        let old = frame.size
        super.setFrameSize(newSize)
        let natural = naturalWidth
        if newSize.height != old.height || !(old.width >= natural && newSize.width >= natural) { needsDisplay = true }
    }

    /// The width that shows every rank.
    var naturalWidth: CGFloat {
        badges.enumerated().reduce(4) { width, entry in
            width + CapsuleLabel.textWidth(entry.element.text, font: entry.element.font)
                + (entry.offset > 0 ? CapsuleLabel.textWidth(Self.separator, font: Self.rankFont) : 0)
        }
    }

    func configure(venue: VenueCatalog.Venue?, metrics: JournalMetrics?) {
        var list: [Badge] = []
        var tips: [String] = []
        if let venue {
            list.append(Badge(text: venue.abbreviation, color: .secondaryLabelColor, font: Self.venueFont))
            tips.append(venue.fullName ?? venue.abbreviation)
        }
        // CCF: easyScholar's answer, else the built-in list of well-known venues.
        if let ccf = metrics?.ccf ?? venue?.ccf {
            list.append(Badge(text: "CCF-\(ccf)", color: .tertiaryLabelColor, font: Self.rankFont))
            tips.append(String(localized: "中国计算机学会推荐：\(ccf) 类"))
        }
        if let metrics {
            if let zone = metrics.casZone ?? metrics.casBaseZone {
                let text = String(localized: "中科院\(zone)区") + (metrics.casTop ? " Top" : "")
                list.append(Badge(text: text, color: .tertiaryLabelColor, font: Self.rankFont))
            }
            if let quartile = metrics.jcrQuartile {
                list.append(Badge(text: "Q\(quartile)", color: .tertiaryLabelColor, font: Self.rankFont))
            }
            if let value = metrics.impactFactor {
                list.append(Badge(text: "IF \(JournalMetrics.format(value))", color: .tertiaryLabelColor, font: Self.rankFont))
            }
            if !metrics.summary.isEmpty { tips.append(metrics.summary) }
        }
        badges = list
        toolTip = tips.isEmpty ? nil : tips.joined(separator: "\n")
        setAccessibilityValue(list.map(\.text).joined(separator: ", "))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !badges.isEmpty else {
            CapsuleLabel.drawText("—", in: NSRect(x: 2, y: 0, width: 20, height: bounds.height), color: .tertiaryLabelColor,
                                  font: ItemListMetrics.bodyFont, flipped: true, scale: window?.backingScaleFactor ?? 2)
            return
        }
        let scale = window?.backingScaleFactor ?? 2
        let separatorWidth = CapsuleLabel.textWidth(Self.separator, font: Self.rankFont)
        var x: CGFloat = 2
        let limit = bounds.width - 2
        for (index, badge) in badges.enumerated() {
            let lead = index > 0 ? separatorWidth : 0
            var width = CapsuleLabel.textWidth(badge.text, font: badge.font)
            if x + lead + width > limit {
                // The venue always shows, truncated; ranks that do not fit are left out.
                guard index == 0 else { return }
                width = max(limit - x, 24)
            }
            if lead > 0 {
                CapsuleLabel.drawText(Self.separator, in: NSRect(x: x, y: 0, width: lead, height: bounds.height), color: .tertiaryLabelColor,
                                      font: Self.rankFont, flipped: true, scale: scale, centered: false)
            }
            CapsuleLabel.drawText(badge.text, in: NSRect(x: x + lead, y: 0, width: width, height: bounds.height), color: badge.color,
                                  font: badge.font, flipped: true, scale: scale, centered: false)
            x += lead + width
        }
    }
}

final class VenueCell: NSTableCellView, ContentSized {
    static let identifier = NSUserInterfaceItemIdentifier("VenueCell")
    let badges = VenueBadgesView()
    var contentWidth: CGFloat { badges.naturalWidth }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        badges.translatesAutoresizingMaskIntoConstraints = false
        badges.setAccessibilityIdentifier("venueBadges")
        addSubview(badges)
        NSLayoutConstraint.activate([
            badges.leadingAnchor.constraint(equalTo: leadingAnchor),
            badges.trailingAnchor.constraint(equalTo: trailingAnchor),
            badges.topAnchor.constraint(equalTo: topAnchor),
            badges.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }
}
