import AppKit

/// 标记工具栏, as Preview has it: one 标记 button in the toolbar shows a bar of the annotation tools over the top of
/// the pages. The tools are drawn in one colour, like the rest of the toolbar; the chosen tool's colour (and its pen
/// width, or the eraser's size) is in the well at the end, then 工具条设置. It lies along the top of the pages or down
/// their left side (`MarkupBarDock` places it); what is not a button on it is taken hold of to move it.
final class MarkupBar: NSView {
    /// A tool clicked: the controller decides what that means (clicking the chosen one again puts it down).
    var onTool: ((AnnotationTool) -> Void)?
    /// The well clicked: the controller shows the chosen tool's menu under `anchor`.
    var onStyle: ((_ anchor: NSView) -> Void)?

    var onSettings: (() -> Void)?
    /// Taken hold of and moved (points in the window), and let go.
    var onDrag: ((_ phase: DragPhase, _ point: NSPoint) -> Void)?
    enum DragPhase { case began, moved, ended }

    /// How it looks (设置 ▸ 阅读 ▸ 工具条).
    struct Look: Equatable {
        var transparency = 0.4
        var size = MarkupBarSize.regular
        var highlight = MarkupBarHighlight.ink
        var hiddenTools: [String] = []
    }
    var look = Look() {
        didSet {
            guard look != oldValue else { return }
            applyLook()
            showTools()
        }
    }

    private(set) var toolButtons: [AnnotationTool: MarkupToolButton] = [:]
    let styleWell = MarkupStyleWell()
    private let settingsButton = MarkupIconButton(symbol: "gearshape", title: String(localized: "工具条设置…"))
    private let grip = MarkupGrip()
    private var dividers: [(view: MarkupDivider, before: [AnnotationTool])] = []
    private let stack = MarkupStack()
    private let background = MarkupBackground()
    private let puck = MarkupPuck()
    private var tool = AnnotationTool.select
    private var toolColor: NSColor?
    /// The bar's thickness: a tool's side and 5 points on either side.
    var thickness: CGFloat { look.size.side + 10 }

    /// Down the left side rather than along the top.
    private(set) var isVertical = false
    private var side: CGFloat = 0
    private var lengthwise: [NSLayoutConstraint] = []

    /// How long it is, whichever way it lies: everything on it is as wide as it is high.
    var length: CGFloat { isVertical ? fittingSize.height : fittingSize.width }

    /// Taken hold of: it is lifted off the page.
    var isLifted = false { didSet { if isLifted != oldValue { updateShadow() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // The bar lies on the page, which is white in either appearance: it takes the page's light look, so its dark
        // symbols read over the paper through the glass (white ones vanished over it in Dark Mode).
        appearance = NSAppearance(named: .aqua)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(String(localized: "标记工具栏"))
        setAccessibilityIdentifier("readerMarkupBar")

        var views: [NSView] = [grip]
        func divide(after group: [AnnotationTool]) {
            let divider = MarkupDivider()
            dividers.append((divider, group))
            views.append(divider)
        }
        var group: [AnnotationTool] = []
        for tool in AnnotationTool.allCases {
            let button = MarkupToolButton(tool: tool)
            button.target = self
            button.action = #selector(toolClicked(_:))
            toolButtons[tool] = button
            views.append(button)
            group.append(tool)
            // The pointer, then the tools that mark text, then the ones that draw, then the eraser.
            if tool == .select || tool == .strikeOut || tool == .rectangle { divide(after: group); group = [] }
        }
        styleWell.target = self
        styleWell.action = #selector(styleClicked(_:))
        views.append(styleWell)
        divide(after: [.select])
        settingsButton.target = self
        settingsButton.action = #selector(settingsClicked(_:))
        settingsButton.setAccessibilityIdentifier("markupSettings")
        views.append(settingsButton)

        views.forEach(stack.addArrangedSubview)
        stack.spacing = 3
        stack.detachesHiddenViews = true
        stack.onLayout = { [weak self] in self?.placePuck(animated: false) }
        for view in [background, stack] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        addSubview(puck, positioned: .below, relativeTo: stack)
        NSLayoutConstraint.activate([background, stack].flatMap { view in
            [view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor),
             view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor)]
        })
        applyLook()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    /// Lies along the top or down the side, in at most `room` points: in a small window the tools are a little smaller.
    func arrange(vertical: Bool, room: CGFloat) {
        let shown = stack.arrangedSubviews.filter { !$0.isHidden }
        let tools = CGFloat(shown.count { $0 is MarkupButton }), lines = CGFloat(shown.count { $0 is MarkupDivider })
        let rest = MarkupGrip.length + lines * MarkupDivider.length + CGFloat(shown.count - 1) * stack.spacing + 12
        let side = min(look.size.side, max(22, ((room - rest) / tools).rounded(.down)))
        guard vertical != isVertical || side != self.side || lengthwise.first?.constant != thickness else { return }
        isVertical = vertical
        self.side = side
        stack.orientation = vertical ? .vertical : .horizontal
        stack.alignment = vertical ? .centerX : .centerY
        let across = (thickness - side) / 2
        stack.edgeInsets = vertical ? NSEdgeInsets(top: 5, left: across, bottom: 7, right: across) : NSEdgeInsets(top: across, left: 5, bottom: across, right: 7)
        for button in stack.arrangedSubviews.compactMap({ $0 as? MarkupButton }) { button.side = side }
        dividers.forEach { $0.view.isVertical = !vertical }
        grip.isVertical = vertical
        NSLayoutConstraint.deactivate(lengthwise)
        lengthwise = [(vertical ? widthAnchor : heightAnchor).constraint(equalToConstant: thickness)]
        NSLayoutConstraint.activate(lengthwise)
        background.cornerRadius = thickness / 2
    }

    /// Shows `tool` as chosen and the well in its colour (empty for the pointer, which has none).
    func update(tool: AnnotationTool, style: MarkupStyleWell.Style) {
        let moved = tool != self.tool
        self.tool = tool
        styleWell.style = style
        if case .color(let color) = style { toolColor = color } else { toolColor = nil }
        for (each, button) in toolButtons { button.state = each == tool ? .on : .off }
        showTools()
        colorPuck()
        if moved { placePuck(animated: true) }
    }

    /// The tools chosen for the bar, and the one in use wherever it came from.
    private func showTools() {
        for (each, button) in toolButtons {
            let hidden = each != .select && each != tool && look.hiddenTools.contains(each.key)
            if button.isHidden != hidden { button.isHidden = hidden }
        }
        // A line between two groups that are both there.
        for (divider, group) in dividers {
            let hidden = group.allSatisfy { toolButtons[$0]?.isHidden != false }
            if divider.isHidden != hidden { divider.isHidden = hidden }
        }
    }

    private func applyLook() {
        background.transparency = look.transparency
        // Over letters that show through, what is on the bar has a faint light round it.
        let halo = max(0, (look.transparency - 0.45) / 0.55)
        for view in stack.arrangedSubviews { (view as? MarkupButton)?.halo = halo; (view as? MarkupGrip)?.halo = halo }
        updateShadow()
        colorPuck()
    }

    private func updateShadow() {
        let shadow = NSShadow()
        // Clear glass has its own edge; a shadow would be seen through it as a grey haze.
        let depth = 1 - look.transparency
        shadow.shadowColor = NSColor.black.withAlphaComponent(isLifted ? 0.1 + 0.12 * depth : 0.03 + 0.11 * depth)
        shadow.shadowBlurRadius = isLifted ? 18 : 9
        shadow.shadowOffset = NSSize(width: 0, height: isLifted ? -7 : -2)
        self.shadow = shadow
    }

    // MARK: The chosen tool's circle

    private func colorPuck() {
        let color: NSColor = switch look.highlight {
        case .ink: MarkupPuck.ink
        case .accent: .controlAccentColor
        case .tool: toolColor ?? MarkupPuck.ink
        }
        puck.color = color
        for button in toolButtons.values { button.chosenTint = color.isLight ? NSColor(white: 0.1, alpha: 1) : .white }
    }

    /// Under the chosen tool; from the one before it glides there.
    private func placePuck(animated: Bool) {
        guard let button = toolButtons[tool], !button.isHidden else { return puck.isHidden = true }
        if animated { layoutSubtreeIfNeeded() }
        let place = button.convert(button.bounds, to: self)
        guard place.width > 0 else { return }
        puck.isHidden = false
        puck.move(to: place, animated: animated && window != nil && !isHidden)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colorPuck()
    }

    @objc private func toolClicked(_ sender: MarkupToolButton) { onTool?(sender.tool) }
    @objc private func styleClicked(_ sender: NSView) { onStyle?(sender) }

    @objc private func settingsClicked(_ sender: NSView) { onSettings?() }

    // MARK: Moving it

    /// What is not a button is the bar itself.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var pressed: NSPoint?
    private var isDragging = false

    override func mouseDown(with event: NSEvent) {
        pressed = event.locationInWindow
        NSCursor.moveInAnyDirection.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        let point = event.locationInWindow
        if !isDragging {
            guard hypot(point.x - pressed.x, point.y - pressed.y) > 3 else { return }
            isDragging = true
            onDrag?(.began, pressed)
        }
        NSCursor.moveInAnyDirection.set()
        onDrag?(.moved, point)
    }

    override func mouseUp(with event: NSEvent) {
        pressed = nil
        NSCursor.moveInAnyDirection.set()
        guard isDragging else { return }
        isDragging = false
        onDrag?(.ended, event.locationInWindow)
    }
}

/// The tools in a row, which says when it has put them in their places.
final class MarkupStack: NSStackView {
    var onLayout: () -> Void = {}
    override func layout() {
        super.layout()
        onLayout()
    }
}

/// What the bar is made of: frosted glass, so that what is on the page behind it is a soft blur of light and colour; the
/// more transparent it is made, the less of the frost there is, down to Liquid Glass with the page plain to read.
///
/// The system's clear glass is not clear enough for that: it blurs and greys what is behind it, the more so the more tinted
/// the person has made Liquid Glass in System Settings. So only its edge is used, where it bends the light; inside that
/// there is nothing but a breath of white.
final class MarkupBackground: NSView {
    private let lens = NSView()
    private let lensMask = CALayer()
    private let frost = NSVisualEffectView()
    private let veil = NSView(), edge = NSView()
    private let shine = CAGradientLayer(), shineShape = CAShapeLayer()

    var transparency = 0.4 { didSet { if transparency != oldValue { apply() } } }
    var cornerRadius: CGFloat = 22 { didSet { if cornerRadius != oldValue { round() } } }

    init() {
        super.init(frame: .zero)
        frost.material = .popover
        frost.blendingMode = .withinWindow
        frost.state = .active
        for view in [lens, frost, veil, edge] {
            view.wantsLayer = true
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        if #available(macOS 26, *), !UserDefaults.standard.bool(forKey: "FolioPreviewNoGlass") {
            let glass = NSGlassEffectView()
            glass.style = .clear
            glass.frame = lens.bounds
            glass.autoresizingMask = [.width, .height]
            lens.addSubview(glass)
        }
        lens.layer?.mask = lensMask
        edge.layer?.borderWidth = 0.5
        // Light from the upper left, caught again at the lower right.
        shine.startPoint = CGPoint(x: 0.1, y: 1)
        shine.endPoint = CGPoint(x: 0.9, y: 0)
        shine.colors = [1, 0.3, 0.15, 0.3, 0.9].map { NSColor.white.withAlphaComponent($0).cgColor }
        shineShape.fillColor = nil
        shineShape.strokeColor = .black
        shineShape.lineWidth = 1.2
        shine.mask = shineShape
        edge.layer?.addSublayer(shine)
        round()
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    private func round() {
        if #available(macOS 26, *) { lens.subviews.forEach { ($0 as? NSGlassEffectView)?.cornerRadius = cornerRadius } }
        for view in [frost, veil, edge] as [NSView] {
            view.layer?.cornerRadius = cornerRadius
            view.layer?.masksToBounds = true
        }
        lensMask.contents = Self.edgeMask(radius: cornerRadius)
        lensMask.contentsScale = 2
        lensMask.contentsCenter = CGRect(x: 0.5, y: 0.5, width: 0.001, height: 0.001)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lensMask.frame = bounds
        shine.frame = bounds
        shineShape.frame = bounds
        let inner = bounds.insetBy(dx: 1, dy: 1), radius = min(cornerRadius - 1, inner.width / 2, inner.height / 2)
        shineShape.path = radius > 0 ? CGPath(roundedRect: inner, cornerWidth: radius, cornerHeight: radius, transform: nil) : nil
        CATransaction.commit()
    }

    /// A round shape's outer ten points, whole at its edge and gone at the last; stretched from its middle.
    private static func edgeMask(radius: CGFloat) -> CGImage? {
        let scale: CGFloat = 2, side = radius * 2, pixels = Int(side * scale)
        guard pixels > 0, let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setBlendMode(.copy)
        let steps = 24, band: CGFloat = 10
        for step in 0...steps {
            let part = CGFloat(step) / CGFloat(steps)
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: pow(1 - part, 1.6)))
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: band * part, dy: band * part))
        }
        return context.makeImage()
    }

    private func apply() {
        let t = min(max(transparency, 0), 1), clear = max(0, (t - 0.5) / 0.5)
        // The frost stays whole for the first half (only its white thins), then melts away from the clear glass.
        frost.alphaValue = pow(1 - clear, 1.4)
        frost.isHidden = clear >= 1
        lens.isHidden = clear <= 0
        veil.layer?.backgroundColor = NSColor.white.withAlphaComponent(t <= 0.5 ? 0.92 - 1.3 * t : 0.27 - 0.17 * clear).cgColor
        edge.layer?.borderColor = NSColor.black.withAlphaComponent(0.1 + 0.08 * clear).cgColor
        shine.opacity = Float(0.35 + 0.65 * clear)
    }
}

/// The circle under the chosen tool: one drop of colour, a little lighter at its top, that glides from tool to tool.
final class MarkupPuck: NSView {
    static let ink = NSColor(srgbRed: 0.17, green: 0.175, blue: 0.19, alpha: 1)
    private let fill = CAGradientLayer()

    var color = MarkupPuck.ink { didSet { paint() } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = .black
        layer?.shadowOpacity = 0.2
        layer?.shadowRadius = 2.5
        layer?.shadowOffset = CGSize(width: 0, height: -1)
        fill.borderWidth = 0.5
        fill.startPoint = CGPoint(x: 0.5, y: 1)
        fill.endPoint = CGPoint(x: 0.5, y: 0)
        layer?.addSublayer(fill)
        paint()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let base = color.usingColorSpace(.sRGB)?.withAlphaComponent(1) ?? Self.ink
            let top = base.blended(withFraction: base.isLight ? 0.3 : 0.16, of: .white) ?? base
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.2)
            fill.colors = [top.cgColor, base.cgColor]
            fill.borderColor = (base.isLight ? NSColor.black.withAlphaComponent(0.12) : NSColor.white.withAlphaComponent(0.16)).cgColor
            CATransaction.commit()
        }
    }

    func move(to place: NSRect, animated: Bool) {
        let side = min(place.width, place.height) - 2
        let new = NSRect(x: place.midX - side / 2, y: place.midY - side / 2, width: side, height: side)
        guard new != frame else { return }
        let from = layer?.presentation()?.position ?? layer?.position
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = new
        fill.frame = NSRect(origin: .zero, size: new.size)
        fill.cornerRadius = side / 2
        layer?.shadowPath = CGPath(ellipseIn: fill.frame, transform: nil)
        CATransaction.commit()
        guard animated, let layer, let from, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let glide = CASpringAnimation(keyPath: "position")
        glide.stiffness = 420
        glide.damping = 32
        glide.isAdditive = true
        glide.fromValue = NSValue(point: NSPoint(x: from.x - layer.position.x, y: from.y - layer.position.y))
        glide.toValue = NSValue(point: .zero)
        glide.duration = glide.settlingDuration
        layer.add(glide, forKey: "glide")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private extension NSColor {
    /// Whether dark reads better on it than white.
    var isLight: Bool {
        guard let rgb = usingColorSpace(.sRGB) else { return false }
        return 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent > 0.6
    }
}

extension NSCursor {
    /// Arrows to all four sides: what is under the pointer can be moved. (AppKit has none of its own to give.)
    static let moveInAnyDirection: NSCursor = {
        let side: CGFloat = 24
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let path = NSBezierPath(), middle = side / 2, reach: CGFloat = 9, head: CGFloat = 3.2, half: CGFloat = 0.75, neck = reach - head
            // One arrow, from the middle up, and turned to the other three sides.
            let arrow: [(CGFloat, CGFloat)] = [(half, half), (half, neck), (head, neck), (0, reach), (-head, neck), (-half, neck), (-half, half)]
            for turn in 0..<4 {
                for (index, (x, y)) in arrow.enumerated() {
                    let (a, b): (CGFloat, CGFloat) = switch turn { case 0: (x, y); case 1: (-y, x); case 2: (-x, -y); default: (y, -x) }
                    let point = NSPoint(x: middle + a, y: middle + b)
                    if turn == 0, index == 0 { path.move(to: point) } else { path.line(to: point) }
                }
            }
            path.close()
            path.lineJoinStyle = .round
            path.lineWidth = 2.4
            NSColor.white.setStroke()
            path.stroke()
            NSColor.black.setFill()
            path.fill()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: side / 2, y: side / 2))
    }()
}

/// The end the bar is taken by: two short rows of dots.
final class MarkupGrip: NSView {
    static let length: CGFloat = 14
    var halo = 0.0 { didSet { if halo != oldValue { needsDisplay = true } } }
    var isVertical = false { didSet { if isVertical != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        toolTip = String(localized: "拖动以移动工具条")
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override var intrinsicContentSize: NSSize { isVertical ? NSSize(width: 24, height: Self.length) : NSSize(width: Self.length, height: 24) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.32 + 0.2 * halo).setFill()
        for row in [-2.5, 2.5] as [CGFloat] {
            for step in [-5, 0, 5] as [CGFloat] {
                let x = bounds.midX + (isVertical ? step : row), y = bounds.midY + (isVertical ? row : step)
                NSBezierPath(ovalIn: NSRect(x: x - 1.25, y: y - 1.25, width: 2.5, height: 2.5)).fill()
            }
        }
    }
}

/// A hairline between groups of tools, across the way the bar lies.
final class MarkupDivider: NSView {
    static let length: CGFloat = 9
    var isVertical = true { didSet { if isVertical != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }

    override var intrinsicContentSize: NSSize { isVertical ? NSSize(width: Self.length, height: 20) : NSSize(width: 20, height: Self.length) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        (isVertical ? NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height) : NSRect(x: 0, y: bounds.midY - 0.5, width: bounds.width, height: 1)).fill()
    }
}

/// A button on the bar: as wide as it is high, so that the fill under the pointer or of the chosen tool is a circle.
class MarkupButton: NSButton {
    fileprivate var hovering = false { didSet { needsDisplay = true } }
    /// How much light there is round the symbol (on clear glass, over the page's letters).
    var halo = 0.0 { didSet { if halo != oldValue { needsDisplay = true } } }
    private var sides: [NSLayoutConstraint] = []

    var side: CGFloat = 34 {
        didSet {
            guard side != oldValue else { return }
            sides.forEach { $0.constant = side }
            needsDisplay = true
        }
    }

    fileprivate init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        // The cell's own pressed and on looks (a square fill) give way to the round one drawn here.
        (cell as? NSButtonCell)?.highlightsBy = []
        (cell as? NSButtonCell)?.showsStateBy = []
        translatesAutoresizingMaskIntoConstraints = false
        sides = [widthAnchor.constraint(equalToConstant: side), heightAnchor.constraint(equalToConstant: side)]
        NSLayoutConstraint.activate(sides)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override var state: NSControl.StateValue { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { false }
    // The bezel's insets (it has none drawn here) would make the frame taller than the points laid out.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    fileprivate func fillCircle(_ color: NSColor) {
        let diameter = min(bounds.width, bounds.height)
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: (bounds.width - diameter) / 2, y: (bounds.height - diameter) / 2, width: diameter, height: diameter)).fill()
    }

    /// The middle of what is drawn in `image`, from the middle of the image: symbols have room on one side or the other
    /// (for the line of text they are made to stand on), which put them off the circle's centre.
    private lazy var inkOffset: CGPoint = image.map { Self.inkOffset(of: $0) } ?? .zero

    private static func inkOffset(of image: NSImage) -> CGPoint {
        let scale: CGFloat = 4, width = Int(ceil(image.size.width * scale)), height = Int(ceil(image.size.height * scale))
        guard width > 0, height > 0, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .zero }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return .zero }
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            for x in 0..<width where data[(y * width + x) * 4 + 3] > 40 {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right >= left else { return .zero }
        // The context's rows run from the top down.
        return CGPoint(x: (CGFloat(left + right + 1) - CGFloat(width)) / 2 / scale, y: (CGFloat(height) - CGFloat(top + bottom + 1)) / 2 / scale)
    }

    fileprivate func drawSymbol(_ image: NSImage, _ tint: NSColor, glows: Bool = true) {
        // Smaller tools in a small window have smaller symbols.
        let scale = side / 34, size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let tinted = NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        let up: CGFloat = isFlipped ? -1 : 1
        let place = NSRect(x: (bounds.width - size.width) / 2 - inkOffset.x * scale, y: (bounds.height - size.height) / 2 - inkOffset.y * scale * up,
                           width: size.width, height: size.height)
        if glows, halo > 0 {
            // The letters behind it fade towards it; between the tools they are plain.
            let light = NSGradient(colorsAndLocations: (.white.withAlphaComponent(0.86 * halo), 0), (.white.withAlphaComponent(0.78 * halo), 0.5), (.white.withAlphaComponent(0), 1))
            light?.draw(in: NSBezierPath(ovalIn: bounds), relativeCenterPosition: .zero)
        }
        tinted.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

/// A symbol on the bar that does something, rather than being chosen.
final class MarkupIconButton: MarkupButton {
    init(symbol: String, title: String) {
        super.init()
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?.withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        toolTip = title
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override func draw(_ dirtyRect: NSRect) {
        if hovering || isHighlighted { fillCircle(.labelColor.withAlphaComponent(isHighlighted ? 0.14 : 0.08)) }
        if let image { drawSymbol(image, halo > 0.3 ? .labelColor : .secondaryLabelColor) }
    }
}

/// A tool on the bar: its symbol in the label colour, on a round fill under the pointer; the chosen one is on the bar's own
/// circle (`MarkupPuck`).
final class MarkupToolButton: MarkupButton {
    let tool: AnnotationTool
    /// The symbol's colour on the circle.
    var chosenTint = NSColor.white { didSet { if chosenTint != oldValue { needsDisplay = true } } }

    init(tool: AnnotationTool) {
        self.tool = tool
        super.init()
        setButtonType(.toggle)
        (cell as? NSButtonCell)?.highlightsBy = []
        (cell as? NSButtonCell)?.showsStateBy = []
        image = tool == .select ? Self.pointer(filled: false) : NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.title)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
        toolTip = String(localized: "\(tool.title)（⌃⌘\(tool.keyEquivalent.uppercased())）")
        setAccessibilityLabel(tool.title)
        setAccessibilityIdentifier("markupTool-\(tool.key)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override func draw(_ dirtyRect: NSRect) {
        if state != .on, hovering || isHighlighted { fillCircle(.labelColor.withAlphaComponent(isHighlighted ? 0.13 : 0.07)) }
        guard let image else { return }
        state == .on ? drawSymbol(tool == .select ? Self.pointer(filled: true) : image, chosenTint, glows: false) : drawSymbol(image, .labelColor)
    }

    /// The pointer, pointing straight into the corner: the same on both sides of the line through the circle's centre. (The
    /// system's symbol leans to one side, and looked out of place in a circle.)
    static func pointer(filled: Bool) -> NSImage {
        let side: CGFloat = 17
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let path = NSBezierPath()
            // Each point and its mirror image in the diagonal.
            let tip = NSPoint(x: 2.6, y: side - 2.6), wing = NSPoint(x: 14.6, y: side - 7), notch = NSPoint(x: 9.2, y: side - 9.2)
            path.move(to: tip)
            path.line(to: wing)
            path.line(to: notch)
            path.line(to: NSPoint(x: side - wing.y, y: side - wing.x))
            path.close()
            path.lineJoinStyle = .round
            path.lineWidth = 1.5
            NSColor.black.setStroke()
            path.stroke()
            if filled { NSColor.black.setFill(); path.fill() }
            return true
        }
    }
}

/// The chosen tool's colour (a ring for the eraser): its menu has the colours, widths and sizes.
final class MarkupStyleWell: MarkupButton {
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

    override init() {
        super.init()
        toolTip = String(localized: "颜色与样式")
        setAccessibilityLabel(String(localized: "颜色与样式"))
        setAccessibilityIdentifier("markupStyle")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled, hovering || isHighlighted { fillCircle(.labelColor.withAlphaComponent(isHighlighted ? 0.14 : 0.08)) }
        let size = (side * 0.62).rounded()
        let dot = NSRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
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
    }
}
