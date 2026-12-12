import AppKit

/// 标记工具栏, as Preview has it: one 标记 button in the toolbar shows a bar of the annotation tools over the top of
/// the pages. The tools are drawn in one colour, like the rest of the toolbar; the chosen tool's colour (and its pen
/// width, or the eraser's size) is in the well at the end, the one place colour shows.
final class MarkupBar: NSView {
    /// A tool clicked: the controller decides what that means (clicking the chosen one again puts it down).
    var onTool: ((AnnotationTool) -> Void)?
    /// The well clicked: the controller shows the chosen tool's menu under `anchor`.
    var onStyle: ((_ anchor: NSView) -> Void)?

    private(set) var toolButtons: [AnnotationTool: MarkupToolButton] = [:]
    let styleWell = MarkupStyleWell()
    private let background: NSView

    override init(frame: NSRect) {
        if #available(macOS 26, *), !UserDefaults.standard.bool(forKey: "FolioPreviewNoGlass") {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 18
            // Over a page of black text clear glass lets the words show through the tools: a frosted fill inside the
            // glass keeps the symbols legible (a tint would darken it instead).
            let frost = FrostView()
            frost.wantsLayer = true
            frost.layer?.cornerRadius = 18
            frost.layer?.cornerCurve = .continuous
            glass.contentView = frost
            glass.translatesAutoresizingMaskIntoConstraints = false
            background = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .withinWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 18
            effect.layer?.masksToBounds = true
            effect.layer?.borderWidth = 0.5
            effect.layer?.borderColor = NSColor.separatorColor.cgColor
            background = effect
        }
        super.init(frame: frame)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(String(localized: "标记工具栏"))
        setAccessibilityIdentifier("readerMarkupBar")

        var views: [NSView] = []
        for tool in AnnotationTool.allCases {
            let button = MarkupToolButton(tool: tool)
            button.target = self
            button.action = #selector(toolClicked(_:))
            toolButtons[tool] = button
            views.append(button)
            // The pointer, then the tools that mark text, then the ones that draw, then the eraser.
            if tool == .select || tool == .strikeOut || tool == .rectangle { views.append(Self.divider()) }
        }
        styleWell.target = self
        styleWell.action = #selector(styleClicked(_:))
        views.append(styleWell)

        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        stack.alignment = .centerY
        stack.setHuggingPriority(.required, for: .vertical)
        for view in [background, stack] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])
        shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.12)
            shadow.shadowBlurRadius = 8
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            return shadow
        }()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    private static func divider() -> NSView {
        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = .separatorColor
        line.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([line.widthAnchor.constraint(equalToConstant: 1), line.heightAnchor.constraint(equalToConstant: 16)])
        let holder = NSView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(line)
        NSLayoutConstraint.activate([
            holder.widthAnchor.constraint(equalToConstant: 9),
            line.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            line.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            holder.heightAnchor.constraint(equalToConstant: 16),
        ])
        return holder
    }

    /// Shows `tool` as chosen and the well in its colour (empty for the pointer, which has none).
    func update(tool: AnnotationTool, style: MarkupStyleWell.Style) {
        for (each, button) in toolButtons { button.state = each == tool ? .on : .off }
        styleWell.style = style
    }

    @objc private func toolClicked(_ sender: MarkupToolButton) { onTool?(sender.tool) }
    @objc private func styleClicked(_ sender: NSView) { onStyle?(sender) }

    // Clicks between the buttons stay on the bar instead of going to the page under it.
    override func mouseDown(with event: NSEvent) {}
}

/// A tool on the bar: its symbol in the label colour, on a soft rounded fill while chosen or under the pointer.
final class MarkupToolButton: NSButton {
    let tool: AnnotationTool
    private var hovering = false { didSet { needsDisplay = true } }

    init(tool: AnnotationTool) {
        self.tool = tool
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.toggle)
        // The cell's own pressed and on looks (a square fill) give way to the rounded one drawn here.
        (cell as? NSButtonCell)?.highlightsBy = []
        (cell as? NSButtonCell)?.showsStateBy = []
        imagePosition = .imageOnly
        image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.title)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        imageScaling = .scaleNone
        toolTip = String(localized: "\(tool.title)（⌃⌘\(tool.keyEquivalent.uppercased())）")
        setAccessibilityLabel(tool.title)
        setAccessibilityIdentifier("markupTool-\(tool.key)")
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 30), heightAnchor.constraint(equalToConstant: 28)])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override var state: NSControl.StateValue { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { false }
    // The bezel's insets (it has none drawn here) would make the frame taller than the 28 points laid out.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func draw(_ dirtyRect: NSRect) {
        let fill: NSColor? = state == .on ? NSColor.labelColor.withAlphaComponent(0.12)
            : hovering || isHighlighted ? NSColor.labelColor.withAlphaComponent(0.06) : nil
        if let fill {
            fill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        guard let image else { return }
        let tint: NSColor = state == .on ? .labelColor : .secondaryLabelColor
        let tinted = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: NSRect(x: ((bounds.width - image.size.width) / 2).rounded(), y: ((bounds.height - image.size.height) / 2).rounded(),
                               width: image.size.width, height: image.size.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

/// The chosen tool's colour (or the eraser's size) with a small chevron: its menu has the colours, widths and sizes.
final class MarkupStyleWell: NSButton {
    enum Style: Equatable {
        case none
        case color(NSColor)
        case eraser
    }

    var style: Style = .none {
        didSet {
            needsDisplay = true
            isEnabled = style != .none
        }
    }
    private var hovering = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        (cell as? NSButtonCell)?.highlightsBy = []
        toolTip = String(localized: "颜色与样式")
        setAccessibilityLabel(String(localized: "颜色与样式"))
        setAccessibilityIdentifier("markupStyle")
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 38), heightAnchor.constraint(equalToConstant: 28)])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override var wantsUpdateLayer: Bool { false }
    // The bezel's insets (it has none drawn here) would make the frame taller than the 28 points laid out.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled, hovering || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.12 : 0.06).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
        let dot = NSRect(x: 7, y: (bounds.height - 16) / 2, width: 16, height: 16)
        switch style {
        case .none:
            // The pointer has no colour: an empty ring, quiet.
            NSColor.quaternaryLabelColor.setStroke()
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 1
            ring.stroke()
        case .color(let color):
            color.setFill()
            NSBezierPath(ovalIn: dot).fill()
            NSColor.labelColor.withAlphaComponent(0.18).setStroke()
            let rim = NSBezierPath(ovalIn: dot.insetBy(dx: 0.25, dy: 0.25))
            rim.lineWidth = 0.5
            rim.stroke()
        case .eraser:
            NSColor.secondaryLabelColor.setStroke()
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 1.5
            ring.stroke()
        }
        guard style != .none,
              let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 8, weight: .semibold)) else { return }
        let tinted = NSImage(size: chevron.size, flipped: false) { rect in
            chevron.draw(in: rect)
            NSColor.secondaryLabelColor.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: NSRect(x: dot.maxX + 4, y: ((bounds.height - chevron.size.height) / 2).rounded(),
                               width: chevron.size.width, height: chevron.size.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

/// The fill under the markup bar's tools, in the page's own colour, mostly opaque; it follows the appearance.
private final class FrostView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.78).cgColor
    }
}
