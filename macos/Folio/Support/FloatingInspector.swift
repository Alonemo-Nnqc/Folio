import AppKit
import SwiftUI

/// The right panel in its floating style (设置 ▸ 通用 ▸ 右侧栏样式): a sheet of glass against the window's right
/// edge, from its top (over the toolbar too) to its bottom, its left corners round as the window's own are; what is under
/// it keeps its width. Its left edge is dragged to make it wider, up to most of the window.
final class FloatingInspector: NSView {
    static let minimumWidth: CGFloat = 280
    static let widthKey = "floatingInspectorWidth"
    /// The corners of a window with a toolbar.
    static var cornerRadius: CGFloat {
        if #available(macOS 27, *) { 16 } else if #available(macOS 26, *) { 26 } else { 10 }
    }
    private let contentHolder = GlassVeil()
    private let grip = FloatingInspectorGrip()
    private var glass: NSView!
    private var width: NSLayoutConstraint!
    private var trailing: NSLayoutConstraint!
    private(set) var isOpen = false
    /// The panel's own button closes it: the toolbar's is under it.
    var onClose: () -> Void = {}
    /// The toolbar's row: what the toolbar has over the panel beside the content is here in the same places.
    static let headerHeight: CGFloat = 52
    static let itemSide: CGFloat = 36
    private static let itemInset: CGFloat = 8

    /// A control as the toolbar shows one: on a capsule of glass.
    static func toolbarItem(_ control: NSView, fixedWidth: CGFloat? = nil) -> NSView {
        control.translatesAutoresizingMaskIntoConstraints = false
        let holder = ToolbarItemContent()
        holder.addSubview(control)
        NSLayoutConstraint.activate([
            control.centerXAnchor.constraint(equalTo: holder.centerXAnchor), control.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            fixedWidth.map { holder.widthAnchor.constraint(equalToConstant: $0) } ?? holder.widthAnchor.constraint(equalTo: control.widthAnchor),
            holder.heightAnchor.constraint(equalToConstant: itemSide),
        ])
        var item: NSView = holder
        if !UserDefaults.standard.bool(forKey: "FolioPreviewNoGlass"), #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = itemSide / 2
            glass.contentView = holder
            item = glass
        } else {
            holder.wantsLayer = true
            holder.layer?.cornerRadius = itemSide / 2
            holder.layer?.borderWidth = 0.5
            holder.layer?.borderColor = NSColor.separatorColor.cgColor
        }
        item.translatesAutoresizingMaskIntoConstraints = false
        return item
    }

    /// Tabs as the toolbar draws them: text on the glass itself, the chosen one on a capsule.
    static func toolbarTabs(_ titles: [String], target: AnyObject?, action: Selector) -> NSSegmentedControl {
        let control = ToolbarTabs(labels: titles, trackingMode: .selectOne, target: target, action: action)
        control.setAccessibilityIdentifier("inspectorTabs")
        control.translatesAutoresizingMaskIntoConstraints = false
        control.widthConstraint = control.widthAnchor.constraint(equalToConstant: 0)
        control.measure()
        control.widthConstraint?.isActive = true
        control.heightAnchor.constraint(equalToConstant: itemSide).isActive = true
        return control
    }

    /// Tabs from `toolbarTabs` in `room` points: their words where those fit, else these symbols (with the words as
    /// their tooltips). Words are as long as the language has them.
    static func fitTabs(_ control: NSSegmentedControl, symbols: [String], in room: CGFloat) {
        guard let tabs = control as? ToolbarTabs else { return }
        let wanted = tabs.wordsWidth <= room ? nil : symbols
        guard wanted != tabs.symbols else { return }
        tabs.symbols = wanted
        tabs.measure()
    }

    /// The same for tabs in the window's toolbar (a system control): words, or symbols that say their word on hover.
    static func fitToolbarTabs(_ control: NSSegmentedControl, titles: [String], symbols: [String], wordWidths: [CGFloat], symbolWidth: CGFloat, compact: Bool) {
        for (index, title) in titles.enumerated() {
            let label = compact ? "" : title, width = compact ? symbolWidth : wordWidths[index]
            guard control.label(forSegment: index) != label || control.width(forSegment: index) != width else { continue }
            control.setLabel(label, forSegment: index)
            control.setImage(compact ? NSImage(systemSymbolName: symbols[index], accessibilityDescription: title) : nil, forSegment: index)
            control.setToolTip(compact ? title : nil, forSegment: index)
            control.setWidth(width, forSegment: index)
        }
    }

    /// The room tabs in the middle of the header have in a panel of this width.
    func roomForTabs(in width: CGFloat) -> CGFloat { width - Self.itemInset - closeWidth - 2 * 10 }

    static func iconButton(_ symbol: String, _ label: String, target: AnyObject?, action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!, target: target, action: action)
        button.isBordered = false
        button.symbolConfiguration = .init(pointSize: 16, weight: .medium)
        button.contentTintColor = .labelColor
        button.toolTip = label
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 34).isActive = true
        button.heightAnchor.constraint(equalToConstant: 34).isActive = true
        return button
    }

    private var closeItem: NSView!
    /// Its button, or the two of them.
    private var closeWidth = FloatingInspector.itemSide
    private var closeButton: NSButton!

    /// Puts `button` beside the panel's own button, on the same capsule (call before `setHeader`).
    func setCloseCompanion(_ button: NSButton) {
        closeItem.removeFromSuperview()
        let pair = NSStackView(views: [button, closeButton])
        pair.spacing = 0
        closeWidth = 72
        let item = Self.toolbarItem(pair, fixedWidth: closeWidth)
        item.translatesAutoresizingMaskIntoConstraints = false
        addSubview(item)
        NSLayoutConstraint.activate([
            item.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.itemInset), item.topAnchor.constraint(equalTo: topAnchor, constant: Self.itemInset),
        ])
        closeItem = item
    }

    /// What the toolbar has over the panel: in its middle (tabs), or at its start and before the panel's button.
    func setHeader(leading: NSView? = nil, center: NSView? = nil, trailing: NSView? = nil) {
        for view in [leading, center, trailing].compactMap({ $0 }) {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: closeItem.centerYAnchor).isActive = true
        }
        leading?.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12).isActive = true
        trailing?.trailingAnchor.constraint(equalTo: closeItem.leadingAnchor, constant: -8).isActive = true
        if let center {
            let room = NSLayoutGuide()
            addLayoutGuide(room)
            NSLayoutConstraint.activate([room.leadingAnchor.constraint(equalTo: leadingAnchor), room.trailingAnchor.constraint(equalTo: closeItem.leadingAnchor),
                                         center.centerXAnchor.constraint(equalTo: room.centerXAnchor)])
        }
    }

    init(in parent: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        contentHolder.clipsToBounds = true
        contentHolder.wantsLayer = true
        // Snapshots cannot draw glass.
        if !UserDefaults.standard.bool(forKey: "FolioPreviewNoGlass"), #available(macOS 26, *) {
            let view = NSGlassEffectView()
            view.cornerRadius = Self.cornerRadius
            view.contentView = contentHolder
            glass = view
        } else {
            let view = NSVisualEffectView()
            view.material = .popover
            view.blendingMode = .withinWindow
            view.state = .active
            view.wantsLayer = true
            view.layer?.cornerRadius = Self.cornerRadius
            view.layer?.cornerCurve = .continuous
            view.layer?.masksToBounds = true
            contentHolder.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(contentHolder)
            NSLayoutConstraint.activate(Self.fill(contentHolder, view))
            glass = view
        }
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        grip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grip)
        let edge = FloatingInspectorEdge()
        let closeButton = Self.iconButton("sidebar.trailing", String(localized: "隐藏右侧栏"), target: self, action: #selector(closeClicked))
        self.closeButton = closeButton
        let close = Self.toolbarItem(closeButton, fixedWidth: Self.itemSide)
        closeItem = close
        closeButton.setAccessibilityIdentifier("closeFloatingInspector")
        for view in [edge, close] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.itemInset), close.topAnchor.constraint(equalTo: topAnchor, constant: Self.itemInset),
        ])
        parent.addSubview(self, positioned: .above, relativeTo: nil)
        let saved = UserDefaults.standard.double(forKey: Self.widthKey)
        width = widthAnchor.constraint(equalToConstant: saved > 0 ? saved : 340)
        width.priority = .defaultHigh
        trailing = trailingAnchor.constraint(equalTo: parent.trailingAnchor)
        // Past the window's edge, which cuts it off there as it does everything: only its left corners are its own.
        NSLayoutConstraint.activate(Self.fill(edge, glass) + [
            glass.topAnchor.constraint(equalTo: topAnchor), glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor, constant: Self.cornerRadius * 2),
            width, trailing,
            widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumWidth),
            // The content stays in sight beside it.
            widthAnchor.constraint(lessThanOrEqualTo: parent.widthAnchor, multiplier: 0.8),
            topAnchor.constraint(equalTo: parent.topAnchor),
            bottomAnchor.constraint(equalTo: parent.bottomAnchor),
            grip.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -EdgePointer.reach),
            grip.widthAnchor.constraint(equalToConstant: EdgePointer.reach * 2 + 1),
            grip.topAnchor.constraint(equalTo: topAnchor),
            grip.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        grip.onDrag = { [weak self] delta, ended in
            guard let self else { return }
            let limit = (self.superview?.bounds.width ?? 1000) * 0.8
            let wanted = min(max(self.frame.width - delta, Self.minimumWidth), limit)
            self.onWidthChange(wanted)
            self.width.constant = wanted
            if ended, !UserDefaults.standard.bool(forKey: "FolioUITesting") { UserDefaults.standard.set(Double(self.width.constant), forKey: Self.widthKey) }
        }
        isHidden = true
        setAccessibilityIdentifier("floatingInspector")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    private static func fill(_ view: NSView, _ other: NSView) -> [NSLayoutConstraint] {
        [view.topAnchor.constraint(equalTo: other.topAnchor), view.bottomAnchor.constraint(equalTo: other.bottomAnchor),
         view.leadingAnchor.constraint(equalTo: other.leadingAnchor), view.trailingAnchor.constraint(equalTo: other.trailingAnchor)]
    }

    func hold(_ content: NSView) {
        content.removeFromSuperview()
        // Under the panel's own row, nothing of it is under the titlebar, however tall the window's tabs make that:
        // SwiftUI would keep its top clear of it, and a scroll view would reach up over what is there (the chat's
        // header row, whose buttons then took no clicks).
        (content as? any SafeAreaRegionsAdjustable)?.safeAreaRegions = []
        content.translatesAutoresizingMaskIntoConstraints = false
        contentHolder.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: contentHolder.topAnchor, constant: Self.headerHeight),
            content.bottomAnchor.constraint(equalTo: contentHolder.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: contentHolder.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: contentHolder.trailingAnchor, constant: -Self.cornerRadius * 2),
        ])
    }

    @objc private func closeClicked() { onClose() }

    func setWidth(_ value: CGFloat) {
        onWidthChange(value)
        width.constant = value
    }

    /// The width it has, or opens with.
    var currentWidth: CGFloat { frame.width > 0 ? frame.width : max(width.constant, Self.minimumWidth) }

    /// The width it has been given (its frame follows at the next layout).
    var nextWidth: CGFloat { max(width.constant, Self.minimumWidth) }

    /// The width it is about to take (a drag, a restored width): its header can make itself fit first.
    var onWidthChange: (CGFloat) -> Void = { _ in }

    func setOpen(_ open: Bool, animated: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        // What was being written in it is done.
        if !open, let responder = window?.firstResponder as? NSView, responder.isDescendant(of: self) { window?.makeFirstResponder(nil) }
        let hidden = width.constant * 0.25
        guard animated, window?.isVisible == true else {
            trailing.constant = 0
            alphaValue = 1
            isHidden = !open
            return
        }
        if open {
            isHidden = false
            alphaValue = 0
            trailing.constant = hidden
            superview?.layoutSubtreeIfNeeded()
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = open ? 1 : 0
            trailing.animator().constant = open ? 0 : hidden
        }, completionHandler: { [weak self] in
            guard let self, !self.isOpen else { return }
            self.isHidden = true
        })
    }

    // What is under the panel is not reached through it.
    // Its top row moves the window, as the toolbar under it would.
    override func mouseDown(with event: NSEvent) {
        if convert(event.locationInWindow, from: nil).y > bounds.height - Self.headerHeight { window?.performDrag(with: event) }
    }
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func mouseMoved(with event: NSEvent) {}

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The edge is before everything at it, on the half outside the panel too.
        if !isHidden, let superview, grip.frame.contains(convert(point, from: superview)) { return grip }
        if let hit = super.hitTest(point) { return hit }
        return !isHidden && frame.contains(point) ? self : nil
    }
}

/// A SwiftUI view whose safe areas can be turned off (NSHostingView).
protocol SafeAreaRegionsAdjustable: NSView {
    var safeAreaRegions: SafeAreaRegions { get set }
}

extension NSHostingView: SafeAreaRegionsAdjustable {}

/// A thin layer of the window's colour over the glass: what is under it shows through, the words on it stay readable.
private final class GlassVeil: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.7).cgColor
        }
    }
}

/// The line along the panel's left side, round its corners.
private final class FloatingInspectorEdge: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = FloatingInspector.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.borderColor = NSColor.separatorColor.cgColor }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// (A control: over the toolbar a press on anything else moves the window.)
private final class FloatingInspectorGrip: NSControl {
    var onDrag: (CGFloat, Bool) -> Void = { _, _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        EdgePointer.shared.add(self) { [weak self] in self.map { [$0.bounds] } ?? [] }
        setAccessibilityIdentifier("floatingInspectorEdge")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        var last = event.locationInWindow.x
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            EdgePointer.cursor.set()
            let x = next.locationInWindow.x
            onDrag(x - last, next.type == .leftMouseUp)
            superview?.superview?.layoutSubtreeIfNeeded()
            last = x
            if next.type == .leftMouseUp { return }
        }
    }
}

/// Dims with its window, as the toolbar's own controls do.
private final class ToolbarItemContent: NSView {
    private var observers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return }
        observers = [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dim() }
            }
        }
        dim()
    }

    // What moves on to another capsule (the panel's own button, when it gets a companion) does not take this one's look along.
    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        subview.alphaValue = 1
    }

    private func dim() { subviews.forEach { $0.alphaValue = window?.isMainWindow == true ? 1 : 0.5 } }
}

private final class ToolbarTabs: NSSegmentedControl {
    override class var cellClass: AnyClass? {
        get { ToolbarTabsCell.self }
        set {}
    }

    var widthConstraint: NSLayoutConstraint?
    /// Drawn as symbols instead of words (a narrow panel).
    var symbols: [String]?
    /// Where each tab is, across the control.
    private(set) var spans: [Range<CGFloat>] = []

    private var wordWidths: [CGFloat] {
        (0..<segmentCount).map { max(ToolbarTabsCell.pitch, ceil(ToolbarTabsCell.text(label(forSegment: $0) ?? "").size().width) + 25) }
    }
    /// The control's width with its words.
    var wordsWidth: CGFloat { wordWidths.reduce(3, +) }

    func measure() {
        var x: CGFloat = 1.5
        spans = []
        for (index, width) in (symbols == nil ? wordWidths : Array(repeating: ToolbarTabsCell.compactPitch, count: segmentCount)).enumerated() {
            setWidth(width, forSegment: index)
            spans.append(x..<(x + width))
            x += width
        }
        widthConstraint?.constant = x + 1.5
        needsDisplay = true
        // A symbol says its word when the pointer rests on it.
        removeAllToolTips()
        guard symbols != nil else { return }
        for (index, span) in spans.enumerated() {
            addToolTip(NSRect(x: span.lowerBound, y: 0, width: span.upperBound - span.lowerBound, height: FloatingInspector.itemSide), owner: self,
                       userData: UnsafeMutableRawPointer(bitPattern: index + 1))
        }
    }

    @objc func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        data.flatMap { label(forSegment: Int(bitPattern: $0) - 1) } ?? ""
    }

    override func mouseDown(with event: NSEvent) {
        // The segments as drawn, rather than as AppKit's own bezel would have them.
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point), let index = spans.firstIndex(where: { $0.contains(point.x) }), index != selectedSegment else { return }
        selectedSegment = index
        needsDisplay = true
        sendAction(action, to: target)
    }

    override var mouseDownCanMoveWindow: Bool { false }
}

private final class ToolbarTabsCell: NSSegmentedCell {
    /// At least (what two Chinese characters take).
    static let pitch: CGFloat = 57
    static let compactPitch: CGFloat = 38

    static func text(_ title: String) -> NSAttributedString {
        NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor])
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let dark = controlView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let tabs = controlView as? ToolbarTabs
        for (index, span) in (tabs?.spans ?? []).enumerated() {
            let pill = NSRect(x: cellFrame.minX + span.lowerBound + 2.5, y: cellFrame.midY - 14, width: span.upperBound - span.lowerBound - 5, height: 28)
            if index == selectedSegment {
                (dark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.12)).setFill()
                NSBezierPath(roundedRect: pill, xRadius: 14, yRadius: 14).fill()
            }
            if let symbols = tabs?.symbols, index < symbols.count,
               let image = NSImage(systemSymbolName: symbols[index], accessibilityDescription: label(forSegment: index))?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium).applying(.init(paletteColors: [.labelColor]))) {
                let size = image.size
                image.draw(in: NSRect(x: pill.midX - size.width / 2, y: pill.midY - size.height / 2, width: size.width, height: size.height),
                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                continue
            }
            let text = Self.text(label(forSegment: index) ?? "")
            let size = text.size()
            text.draw(at: NSPoint(x: pill.midX - size.width / 2, y: pill.midY - size.height / 2))
        }
    }
}
