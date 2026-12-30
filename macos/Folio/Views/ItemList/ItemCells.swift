import AppKit
import FolioCore

/// Sizes of the item list: roomier than AppKit's defaults so a long library does not feel crowded, like Mail's
/// and Finder's larger list sizes.
enum ItemListMetrics {
    static let rowHeight: CGFloat = 32
    static let columnSpacing: CGFloat = 12
    static let iconSize: CGFloat = 18
    static let iconGap: CGFloat = 6
    static let indentation: CGFloat = 18
    /// A symbol in the middle of its row is above the middle of the title's letters by this much.
    static let symbolDrop: CGFloat = 1

    /// Where a row's icon starts in its cell. `room`: papers have their reading ring before it. A row under another has
    /// its icon below the first letter of that one's title.
    static func iconLeading(level: Int, room: Bool) -> CGFloat {
        (room ? 26 : 2) + CGFloat(level) * (iconSize + iconGap - indentation)
    }
    /// Item titles.
    static let titleFont = NSFont.systemFont(ofSize: 14)
    /// Other columns and file rows.
    static let bodyFont = NSFont.systemFont(ofSize: 13)
    /// Notes after a title ("正在检索元数据…", "来自：…"), translation stages.
    static let secondaryFont = NSFont.systemFont(ofSize: 12)
}

/// A cell that can say how wide it is with all it holds on show (its column's edge double-clicked).
protocol ContentSized: NSTableCellView {
    var contentWidth: CGFloat { get }
}

/// Title column: icon (or spinner while retrieving), title, and the "默认" badge on the default file.
final class TitleCell: NSTableCellView, ContentSized {
    static let identifier = NSUserInterfaceItemIdentifier("TitleCell")

    /// How far the paper has been read, before its icon; a click moves it to the next status.
    let ring = ReadingRingButton()
    private var iconLeading: NSLayoutConstraint!
    private var iconMiddle: NSLayoutConstraint!
    let icon = NSImageView()
    let spinner = NSProgressIndicator()
    let label = NSTextField(labelWithString: "")
    let badge = CapsuleBadge()
    /// "已翻译" after the title of a paper that has a translation (issue #15).
    let translatedBadge = CapsuleBadge()
    private let badges = NSStackView()
    /// Translation progress of the item (TRANS-04), at the right edge of the cell.
    let progress = TranslationBar()
    /// What the engine is doing ("翻译段落 34/120"), before the bar.
    let stageLabel = NSTextField(labelWithString: "")
    /// "42%" after the bar, while the engine reports progress.
    let progressLabel = NSTextField(labelWithString: "")
    private var labelBeforeProgress: NSLayoutConstraint!
    /// While translating, the title keeps some room; the stage text truncates first in a narrow column.
    private var titleRoom: NSLayoutConstraint!

    var contentWidth: CGFloat { fittingSize.width }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        imageView = icon
        textField = label
        icon.imageScaling = .scaleProportionallyDown
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityIdentifier("retrievalSpinner")
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.cell?.wraps = false
        label.cell?.truncatesLastVisibleLine = true
        label.allowsExpansionToolTips = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        badges.orientation = .horizontal
        badges.spacing = 4
        badges.detachesHiddenViews = true
        badges.addArrangedSubview(badge)
        translatedBadge.configure(String(localized: "已翻译"), tint: .systemGreen)
        translatedBadge.setContentHuggingPriority(.required, for: .horizontal)
        translatedBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        translatedBadge.setAccessibilityIdentifier("translatedBadge")
        translatedBadge.isHidden = true
        badges.addArrangedSubview(translatedBadge)

        progress.isHidden = true
        progress.setAccessibilityIdentifier("translationProgressBar")
        stageLabel.font = .monospacedDigitSystemFont(ofSize: ItemListMetrics.secondaryFont.pointSize, weight: .regular)
        stageLabel.alignment = .right
        stageLabel.textColor = .secondaryLabelColor
        stageLabel.lineBreakMode = .byTruncatingTail
        stageLabel.isHidden = true
        // In a narrow column the title gives way first, then the bar narrows;
        // what the engine is doing stays readable longest.
        stageLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(740), for: .horizontal)
        // Its box keeps its width (below) while the text changes; only a narrow column makes it give way.
        stageLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        progressLabel.font = .monospacedDigitSystemFont(ofSize: ItemListMetrics.secondaryFont.pointSize, weight: .regular)
        progressLabel.textColor = .secondaryLabelColor
        progressLabel.alignment = .right
        progressLabel.isHidden = true
        progressLabel.setContentHuggingPriority(.required, for: .horizontal)
        progressLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        for view in [ring, icon, spinner, label, badges, stageLabel, progress, progressLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            ring.leadingAnchor.constraint(equalTo: leadingAnchor),
            ring.centerYAnchor.constraint(equalTo: centerYAnchor),
            ring.widthAnchor.constraint(equalToConstant: 22),
            ring.heightAnchor.constraint(equalToConstant: 24),
            icon.widthAnchor.constraint(equalToConstant: ItemListMetrics.iconSize),
            icon.heightAnchor.constraint(equalToConstant: ItemListMetrics.iconSize),
            spinner.centerXAnchor.constraint(equalTo: icon.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: ItemListMetrics.iconGap),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            badges.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 6),
            badges.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            badges.centerYAnchor.constraint(equalTo: centerYAnchor),
            progressLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            progressLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            progress.trailingAnchor.constraint(equalTo: progressLabel.leadingAnchor, constant: -6),
            stageLabel.trailingAnchor.constraint(equalTo: progress.leadingAnchor, constant: -8),
            stageLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            progress.centerYAnchor.constraint(equalTo: centerYAnchor),
            progress.heightAnchor.constraint(equalToConstant: TranslationBar.height),
            progress.widthAnchor.constraint(greaterThanOrEqualToConstant: 32),
            { let width = progress.widthAnchor.constraint(equalToConstant: 64); width.priority = .defaultHigh; return width }(),
            { let width = stageLabel.widthAnchor.constraint(equalToConstant: TranslationProgressBar.stageWidth(font: stageLabel.font!)); width.priority = NSLayoutConstraint.Priority(745); return width }(),
            progressLabel.widthAnchor.constraint(equalToConstant: TranslationProgressBar.percentWidth(font: progressLabel.font!)),
        ])
        labelBeforeProgress = label.trailingAnchor.constraint(lessThanOrEqualTo: stageLabel.leadingAnchor, constant: -8)
        titleRoom = label.widthAnchor.constraint(greaterThanOrEqualToConstant: 64)
        titleRoom.priority = .defaultHigh
        iconLeading = icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2)
        iconLeading.isActive = true
        iconMiddle = icon.centerYAnchor.constraint(equalTo: centerYAnchor)
        iconMiddle.isActive = true
        ring.isHidden = true
    }

    /// The ring of a paper (nil: none, as for files, notes and Markdown documents). `room`: the place of the ring is kept
    /// without one, so titles line up in a list of both.
    func showRing(_ status: ReadStatus?, fraction: Double, room: Bool, onChange: @escaping (ReadStatus) -> Void = { _ in }) {
        ring.isHidden = status == nil
        iconLeading.constant = ItemListMetrics.iconLeading(level: 0, room: room)
        guard let status else { return }
        ring.onChange = onChange
        ring.configure(status, fraction: fraction)
    }

    /// A row under a paper (1) or under its 参考文献 (2).
    func indent(level: Int, room: Bool) { iconLeading.constant = ItemListMetrics.iconLeading(level: level, room: room) }

    private func setIcon(symbol: String, label: String, tint: NSColor) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        icon.contentTintColor = tint
        iconMiddle.constant = ItemListMetrics.symbolDrop
    }

    private func setIcon(ofFile url: URL) {
        icon.image = NSWorkspace.shared.icon(forFile: url.path)
        icon.contentTintColor = nil
        iconMiddle.constant = 0
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    /// A running translation's stage and progress, shown in place.
    func updateTranslation(stage: String, fraction: Double?) {
        TranslationProgressBar.apply(fraction, to: progress)
        progressLabel.isHidden = false
        if stageLabel.stringValue != stage {
            stageLabel.stringValue = stage
            stageLabel.toolTip = stage
            progress.toolTip = stage
        }
        progressLabel.stringValue = "\(Int(((fraction ?? 0) * 100).rounded()))%"
    }

    /// `origin` is the title of the item a trashed file was deleted from (TRASH-03); `translation` is the
    /// stage and progress of a running translation (TRANS-04), shown as text and a progress bar; `translations`
    /// names the translated files the paper already has (双语对照 · Google …), shown as an "已翻译" badge.
    func configureItem(_ item: Item, fileURL: URL?, origin: String? = nil, hasNote: Bool = false,
                       translation: (stage: String, fraction: Double?)? = nil, translations: [String] = []) {
        progress.isHidden = translation == nil
        stageLabel.isHidden = translation == nil
        progressLabel.isHidden = translation == nil
        labelBeforeProgress.isActive = translation != nil
        titleRoom.isActive = translation != nil
        if let translation {
            updateTranslation(stage: translation.stage, fraction: translation.fraction)
        }
        // Set the base font before any attributed text so the smaller secondary run survives.
        label.font = ItemListMetrics.titleFont
        let retrieving = item.kind == .standalone && item.metadataState == .pending
        if retrieving {
            icon.isHidden = true
            spinner.startAnimation(nil)
            label.attributedStringValue = Self.title(item.title, secondary: String(localized: "正在检索元数据…"))
        } else {
            spinner.stopAnimation(nil)
            icon.isHidden = false
            if item.kind == .standalone, let fileURL {
                setIcon(ofFile: fileURL)
            } else {
                setIcon(symbol: Self.symbol(for: item.type), label: item.type.displayName, tint: .secondaryLabelColor)
            }
            if let origin {
                label.attributedStringValue = Self.title(item.title, secondary: String(localized: "来自：\(origin)"))
            } else if hasNote {
                label.attributedStringValue = Self.title(item.title, symbol: "note.text", label: String(localized: "有笔记"))
            } else {
                label.stringValue = item.title
            }
        }
        badge.isHidden = true
        // While a translation runs its bar takes the room; the badge comes back when it is done.
        let translated = !translations.isEmpty && translation == nil && !retrieving
        translatedBadge.isHidden = !translated
        translatedBadge.toolTip = translated ? String(localized: "已翻译：\(translations.joined(separator: "、"))") : nil
        setAccessibilityLabel(item.title + (hasNote ? String(localized: "（有笔记）") : "")
                              + (translated ? String(localized: "（已翻译）") : "")
                              + (translation.map { job in
                                  let percent = job.fraction.map { " \(Int($0 * 100))%" } ?? ""
                                  return String(localized: "（\(job.stage)\(percent)）")
                              } ?? ""))
    }

    /// 多选: the icon becomes a check circle, filled when the row is selected (nil: the usual icon).
    func showCheck(_ checked: Bool?) {
        guard let checked else { return }
        spinner.stopAnimation(nil)
        icon.isHidden = false
        icon.image = NSImage(systemSymbolName: checked ? "checkmark.circle.fill" : "circle",
                             accessibilityDescription: checked ? String(localized: "已选中") : String(localized: "未选中"))?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        icon.contentTintColor = checked ? .controlAccentColor : .tertiaryLabelColor
        iconMiddle.constant = 0
    }

    /// `label` says what the file is (原文, 双语对照 · Google …), so a translation needs no badge of its own.
    func configureFile(_ file: FileRecord, label text: String, url: URL, isDefault: Bool) {
        clearForChild()
        setIcon(ofFile: url)
        label.stringValue = text
        label.font = ItemListMetrics.bodyFont
        toolTip = file.fileName
        badge.configure(String(localized: "默认"), tint: .controlAccentColor)
        badge.isHidden = !isDefault
        translatedBadge.isHidden = true
        badge.setAccessibilityIdentifier("defaultFileBadge")
        setAccessibilityLabel(text + (isDefault ? String(localized: "（默认）") : ""))
    }

    /// An item's note, listed under it like a document: 笔记 and its first words.
    func configureNote(preview: String) {
        clearForChild()
        setIcon(symbol: "note.text", label: String(localized: "笔记"), tint: .secondaryLabelColor)
        let text = NSMutableAttributedString(string: String(localized: "笔记"), attributes: [.font: ItemListMetrics.bodyFont, .foregroundColor: NSColor.labelColor])
        if !preview.isEmpty {
            text.append(NSAttributedString(string: "  " + preview, attributes: [.font: ItemListMetrics.bodyFont, .foregroundColor: NSColor.secondaryLabelColor]))
        }
        label.attributedStringValue = text
        toolTip = String(localized: "双击在标签页中打开笔记")
        badge.isHidden = true
        translatedBadge.isHidden = true
        setAccessibilityLabel(String(localized: "笔记"))
    }

    /// 参考文献 N or 相关论文 N under a paper (REF-03).
    func configureLinkGroup(_ kind: RelationKind, count: Int) {
        clearForChild()
        setIcon(symbol: kind.symbol, label: kind.title, tint: .secondaryLabelColor)
        let text = NSMutableAttributedString(string: kind.title, attributes: [.font: ItemListMetrics.bodyFont, .foregroundColor: NSColor.labelColor])
        text.append(NSAttributedString(string: "  \(count)", attributes: [.font: ItemListMetrics.bodyFont, .foregroundColor: NSColor.secondaryLabelColor]))
        label.attributedStringValue = text
        toolTip = nil
        badge.isHidden = true
        translatedBadge.isHidden = true
        setAccessibilityLabel(label.stringValue)
    }

    /// A paper under another one's references: 作者 · 年份, then its title. Without a file its icon is an outline only.
    func configureLink(_ paper: Item, hasFile: Bool) {
        clearForChild()
        setIcon(symbol: hasFile ? "doc.text.fill" : "doc.text", label: paper.type.displayName, tint: hasFile ? .secondaryLabelColor : .tertiaryLabelColor)
        let lead = [AuthorFormatter.listDisplay(paper.authors), paper.year.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(string: lead.isEmpty ? "" : lead + " · ", attributes: [
            .font: ItemListMetrics.bodyFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style])
        text.append(NSAttributedString(string: paper.title, attributes: [
            .font: ItemListMetrics.bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]))
        label.attributedStringValue = text
        toolTip = hasFile ? paper.title : String(localized: "\(paper.title)\n还没有 PDF")
        badge.isHidden = true
        translatedBadge.isHidden = true
        setAccessibilityLabel(text.string)
    }

    /// What only a paper's own row shows, put away.
    private func clearForChild() {
        showRing(nil, fraction: 0, room: false)
        spinner.stopAnimation(nil)
        progress.isHidden = true
        stageLabel.isHidden = true
        progressLabel.isHidden = true
        labelBeforeProgress.isActive = false
        titleRoom.isActive = false
        icon.isHidden = false
    }

    /// Title followed by a small symbol (e.g. the note indicator, NOTE-03).
    static func title(_ title: String, symbol: String, label: String) -> NSAttributedString {
        let text = NSMutableAttributedString(string: title + "  ", attributes: [
            .foregroundColor: NSColor.labelColor, .font: ItemListMetrics.titleFont])
        let configuration = NSImage.SymbolConfiguration(pointSize: ItemListMetrics.secondaryFont.pointSize, weight: .regular)
            .applying(.init(hierarchicalColor: .secondaryLabelColor))
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(configuration) {
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: -1, width: image.size.width, height: image.size.height)
            text.append(NSAttributedString(attachment: attachment))
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        return text
    }

    /// Title plus a smaller grey note, kept on one line and truncated at the tail.
    static func title(_ title: String, secondary: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(string: title, attributes: [
            .foregroundColor: NSColor.labelColor, .font: ItemListMetrics.titleFont, .paragraphStyle: style])
        text.append(NSAttributedString(string: "   " + secondary, attributes: [
            .foregroundColor: NSColor.secondaryLabelColor, .font: ItemListMetrics.secondaryFont,
            .paragraphStyle: style]))
        return text
    }

    static func symbol(for type: ItemType) -> String {
        switch type {
        case .journalArticle: "doc.text"
        case .conferencePaper: "doc.richtext"
        case .preprint: "doc.plaintext"
        case .book, .bookChapter: "book.closed"
        case .thesis: "graduationcap"
        case .report: "doc.append"
        case .webpage: "globe"
        case .dataset: "tablecells"
        case .other: "doc"
        }
    }
}

/// Plain text column cell.
final class TextCell: NSTableCellView, ContentSized {
    static let identifier = NSUserInterfaceItemIdentifier("TextCell")
    let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        textField = label
        label.font = ItemListMetrics.bodyFont
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    /// Versions of the text, longest first (dates): the cell shows the longest that fits, so a narrow column reads
    /// "11/25" rather than "11月2…".
    private var choices: [String] = []
    /// The widest text of each form: the choice depends on the column's width, not on this date's digits.
    private var samples: [String] = []

    var contentWidth: CGFloat {
        guard let widest = samples.first, let font = label.font else { return label.intrinsicContentSize.width + 4 }
        return (widest as NSString).size(withAttributes: [.font: font]).width + 4
    }

    func configure(_ text: String, secondary: Bool = false) {
        choices = []
        samples = []
        toolTip = nil
        label.stringValue = text
        label.textColor = secondary || text == "—" ? .secondaryLabelColor : .labelColor
    }

    func configure(choices: [String], samples: [String]) {
        self.choices = choices
        self.samples = samples
        label.textColor = .secondaryLabelColor
        toolTip = choices.first
        fitChoice()
    }

    func configure(_ attributed: NSAttributedString) {
        choices = []
        samples = []
        toolTip = nil
        label.attributedStringValue = attributed
    }

    override func layout() {
        super.layout()
        fitChoice()
    }

    private func fitChoice() {
        guard let last = choices.last, let font = label.font else { return }
        let room = bounds.width - 4
        let index = samples.firstIndex { ($0 as NSString).size(withAttributes: [.font: font]).width <= room }
        let pick = index.flatMap { choices.indices.contains($0) ? choices[$0] : nil } ?? last
        if label.stringValue != pick { label.stringValue = pick }
    }
}

/// 分区 column: the 中科院 zone (or JCR quartile) as a tinted capsule, Top in bold (META-30).
final class JournalRankCell: NSTableCellView, ContentSized {
    static let identifier = NSUserInterfaceItemIdentifier("JournalRankCell")
    private let capsule = RankCapsuleView()
    var contentWidth: CGFloat { capsule.naturalWidth + 4 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        capsule.translatesAutoresizingMaskIntoConstraints = false
        addSubview(capsule)
        NSLayoutConstraint.activate([
            capsule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            capsule.trailingAnchor.constraint(equalTo: trailingAnchor),
            capsule.topAnchor.constraint(equalTo: topAnchor),
            capsule.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    func configure(_ metrics: JournalMetrics?) {
        let text = metrics?.rankText
        let tint: NSColor = if let zone = metrics?.casZone ?? metrics?.casBaseZone {
            JournalBadgeTint.cas(zone)
        } else {
            JournalBadgeTint.quartile(metrics?.jcrQuartile ?? 4)
        }
        capsule.configure(text, tint: tint, bold: metrics?.casZone != nil && metrics?.casTop == true)
        toolTip = metrics.flatMap { $0.isIndexed ? $0.badges.map(\.detail).joined(separator: "\n") : nil }
        setAccessibilityLabel(text ?? "—")
    }
}

private final class RankCapsuleView: NSView {
    private var text: String?
    private var tint: NSColor = .systemGray
    private var bold = false

    override var isFlipped: Bool { true }

    private var font: NSFont { bold ? JournalBadgeTint.emphasizedFont : JournalBadgeTint.font }
    var naturalWidth: CGFloat { text.map { CapsuleLabel.textWidth($0, font: font) + CapsuleLabel.tagPadding * 2 } ?? 0 }

    func configure(_ text: String?, tint: NSColor, bold: Bool) {
        guard text != self.text || tint != self.tint || bold != self.bold else { return }
        self.text = text
        self.tint = tint
        self.bold = bold
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let scale = window?.backingScaleFactor ?? 2
        guard let text else {
            CapsuleLabel.drawText("—", in: NSRect(x: 0, y: 0, width: CapsuleLabel.textWidth("—", font: ItemListMetrics.bodyFont), height: bounds.height),
                                  color: .secondaryLabelColor, font: ItemListMetrics.bodyFont, flipped: true, scale: scale)
            return
        }
        let height = CapsuleLabel.tagHeight
        let width = min(naturalWidth, bounds.width - 2)
        let y = ((bounds.height - height) / 2 * scale).rounded() / scale
        CapsuleLabel.draw(text, in: NSRect(x: 0, y: y, width: width, height: height), tint: tint, font: font,
                          padding: CapsuleLabel.tagPadding, appearance: effectiveAppearance, flipped: true, scale: scale)
    }
}

/// Tag chips column cell.
final class TagsCell: NSTableCellView, ContentSized {
    static let identifier = NSUserInterfaceItemIdentifier("TagsCell")
    let chips = TagChipsView()
    var contentWidth: CGFloat { chips.naturalWidth }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        chips.translatesAutoresizingMaskIntoConstraints = false
        chips.setAccessibilityIdentifier("tagChips")
        addSubview(chips)
        NSLayoutConstraint.activate([
            chips.leadingAnchor.constraint(equalTo: leadingAnchor),
            chips.trailingAnchor.constraint(equalTo: trailingAnchor),
            chips.topAnchor.constraint(equalTo: topAnchor),
            chips.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }
}

enum CellText {
    /// 未读 / 62% / 已读.
    static func readStatus(_ status: ReadStatus, fraction: Double) -> NSAttributedString {
        NSAttributedString(string: ReadingRing.label(status, fraction: fraction), attributes: [
            .foregroundColor: status == .reading ? NSColor.controlAccentColor : .secondaryLabelColor,
            .font: NSFont.monospacedDigitSystemFont(ofSize: ItemListMetrics.secondaryFont.pointSize, weight: .regular)])
    }

    /// Right-aligned, tabular digits so a column of impact factors lines up; "—" when unknown.
    static func impactFactor(_ value: Double?) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .right
        guard let value else {
            return NSAttributedString(string: "—", attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: ItemListMetrics.bodyFont,
                                                                 .paragraphStyle: paragraph])
        }
        return NSAttributedString(string: JournalMetrics.format(value), attributes: [
            .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
            .font: NSFont.monospacedDigitSystemFont(ofSize: ItemListMetrics.bodyFont.pointSize, weight: .regular)])
    }

    static func rating(_ value: Int) -> NSAttributedString {
        guard value > 0 else { return NSAttributedString(string: "") }
        let text = NSMutableAttributedString(string: String(repeating: "★", count: value),
                                             attributes: [.foregroundColor: NSColor.systemOrange])
        text.append(NSAttributedString(string: String(repeating: "★", count: 5 - value),
                                       attributes: [.foregroundColor: NSColor.quaternaryLabelColor]))
        return text
    }
}

/// The "默认" capsule after a file name.
final class CapsuleBadge: NSView {
    private(set) var text = ""
    private var tint: NSColor = .controlAccentColor

    override var isFlipped: Bool { true }

    func configure(_ text: String, tint: NSColor) {
        guard text != self.text || tint != self.tint else { return }
        self.text = text
        self.tint = tint
        setAccessibilityLabel(text)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: CapsuleLabel.textWidth(text, font: CapsuleLabel.badgeFont) + CapsuleLabel.badgePadding * 2,
               height: CapsuleLabel.badgeHeight)
    }

    // Accent colour and dark mode resolve at draw time.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        CapsuleLabel.draw(text, in: bounds, tint: tint, font: CapsuleLabel.badgeFont, padding: CapsuleLabel.badgePadding,
                          appearance: effectiveAppearance, flipped: true, scale: window?.backingScaleFactor ?? 2)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
}
