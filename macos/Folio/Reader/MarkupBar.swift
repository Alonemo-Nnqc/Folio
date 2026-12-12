import AppKit

/// 标记工具栏, as Preview has it: one 标记 button in the toolbar shows a bar of the annotation tools over the top of
/// the pages. The tools are drawn in one colour, like the rest of the toolbar; the chosen tool's colour (and its pen
/// width, or the eraser's size) is in the well at the end.
final class MarkupBar: NSView {
    /// A tool clicked: the controller decides what that means (clicking the chosen one again puts it down).
    var onTool: ((AnnotationTool) -> Void)?
    /// The well clicked: the controller shows the chosen tool's menu under `anchor`.
    var onStyle: ((_ anchor: NSView) -> Void)?

    private(set) var toolButtons: [AnnotationTool: MarkupToolButton] = [:]
    let styleWell = MarkupStyleWell()
    private let background: NSView
    /// The bar's height: a tool's 34 points and 5 above and below.
    static let height: CGFloat = 44

    override init(frame: NSRect) {
        if #available(macOS 26, *), !UserDefaults.standard.bool(forKey: "FolioPreviewNoGlass") {
            // Clear glass with the faintest white in it: the page shows through the bar, softened just enough that
            // the tools (in the label colour) stay legible over a line of text behind them.
            let glass = NSGlassEffectView()
            glass.style = .clear
            glass.tintColor = NSColor.white.withAlphaComponent(0.42)
            glass.cornerRadius = Self.height / 2
            glass.translatesAutoresizingMaskIntoConstraints = false
            background = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .withinWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = Self.height / 2
            effect.layer?.masksToBounds = true
            effect.layer?.borderWidth = 0.5
            effect.layer?.borderColor = NSColor.separatorColor.cgColor
            background = effect
        }
        super.init(frame: frame)
        // The bar lies on the page, which is white in either appearance: it takes the page's light look, so its dark
        // symbols read over the paper through the glass (white ones vanished over it in Dark Mode).
        appearance = NSAppearance(named: .aqua)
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
        stack.spacing = 3
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        stack.alignment = .centerY
        stack.setHuggingPriority(.required, for: .vertical)
        for view in [background, stack] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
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
        NSLayoutConstraint.activate([line.widthAnchor.constraint(equalToConstant: 1), line.heightAnchor.constraint(equalToConstant: 20)])
        let holder = NSView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(line)
        NSLayoutConstraint.activate([
            holder.widthAnchor.constraint(equalToConstant: 11),
            line.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            line.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            holder.heightAnchor.constraint(equalToConstant: 20),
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
            .withSymbolConfiguration(.init(pointSize: 17, weight: .regular))
        imageScaling = .scaleNone
        toolTip = String(localized: "\(tool.title)（⌃⌘\(tool.keyEquivalent.uppercased())）")
        setAccessibilityLabel(tool.title)
        setAccessibilityIdentifier("markupTool-\(tool.key)")
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 38), heightAnchor.constraint(equalToConstant: 34)])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override var state: NSControl.StateValue { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { false }
    // The bezel's insets (it has none drawn here) would make the frame taller than the 34 points laid out.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func draw(_ dirtyRect: NSRect) {
        // The chosen tool on a solid accent-coloured fill, so it reads over any page; the others in the label colour.
        let fill: NSColor? = state == .on ? .controlAccentColor
            : hovering || isHighlighted ? NSColor.labelColor.withAlphaComponent(0.08) : nil
        if let fill {
            fill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }
        guard let image else { return }
        let tint: NSColor = state == .on ? .white : .labelColor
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
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 46), heightAnchor.constraint(equalToConstant: 34)])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override var wantsUpdateLayer: Bool { false }
    // The bezel's insets (it has none drawn here) would make the frame taller than the 34 points laid out.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled, hovering || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.14 : 0.08).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }
        let dot = NSRect(x: 8, y: (bounds.height - 20) / 2, width: 20, height: 20)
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
                .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold)) else { return }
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
