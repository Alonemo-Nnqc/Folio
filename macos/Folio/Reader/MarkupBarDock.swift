import AppKit

/// Puts 标记工具栏 in its place over the pages, lets it be dragged to the other one, and tucks it away while it is not
/// used (设置 ▸ 阅读 ▸ 工具条).
@MainActor
final class MarkupBarDock: NSResponder {
    let bar: MarkupBar
    private(set) var placement: MarkupBarPlacement = .top
    private(set) var isShown = false
    /// Let go near the other side: the new place, to be kept in the settings.
    var onPlacement: ((MarkupBarPlacement) -> Void)?
    /// The bar takes the top of the pages, or leaves it: the banner there moves.
    var onTopTaken: ((_ taken: Bool, _ animated: Bool) -> Void)?

    /// 自动隐藏.
    var autoHides = false { didSet { if autoHides != oldValue { autoHides ? used() : untuck() } } }
    private(set) var isTucked = false

    static let margin: CGFloat = 8
    /// How long after its last use the bar goes, and how soon after it was brought back by the edge and not used.
    var idle: Duration = .seconds(8) { didSet { if idle != oldValue, !isTucked { wait(idle) } } }
    private static let glance: Duration = .seconds(2)
    /// The strip along the bar's side of the pages that brings it back.
    private static let edge: CGFloat = 26
    private static let easeInOut = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.2, 1)

    private unowned let container: NSView
    private let slot = MarkupSlot()
    /// Along the side the bar lies on (its middle), and away from it.
    private var along: NSLayoutConstraint!, away: NSLayoutConstraint!
    private var waiting: Task<Void, Never>?
    private var isPointerNear = false
    /// Used since it last came: it stays the longer while after the pointer has left it.
    private var wasUsed = true
    private var isHeld = false
    /// Where it is held (along the bar from its start, and across it), how far its left end was from the pointer as it was
    /// taken hold of, and the side it would go to.
    private var drag: (along: CGFloat, across: CGFloat, left: CGFloat, target: MarkupBarPlacement?)?
    private var pointer = NSPoint.zero
    /// On its way to where it belongs, as a spring lets it go: how far off it was and how fast it went when that began.
    private var glide: (spring: MarkupSpring, along: (from: Double, speed: Double), away: (from: Double, speed: Double), since: CFTimeInterval, until: CFTimeInterval)?
    private var link: CADisplayLink?
    private var trail: [(time: CFTimeInterval, point: NSPoint)] = []
    private var changes = 0

    init(bar: MarkupBar, in container: NSView) {
        self.bar = bar
        self.container = container
        super.init()
        container.addSubview(slot, positioned: .below, relativeTo: bar)
        bar.isHidden = true
        bar.onDrag = { [weak self] phase, point in self?.dragged(phase, point) }
        arrange(vertical: false)
        container.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        EdgePointer.shared.add(bar, cursor: .moveInAnyDirection) { [weak bar] in bar.map { [$0.bounds] } ?? [] }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    // MARK: Its place

    /// The pages' area, under the window's toolbar and beside its sidebar.
    private var area: NSRect { container.safeAreaRect }

    /// At rest its middle is in the middle of its side (`along` 0), the margin from it. What floats over the pages at the
    /// right may lie over a part of the bar; it does not make it move or shrink.
    private func arrange(vertical: Bool) {
        let room = vertical ? area.height : area.width
        bar.arrange(vertical: vertical, room: room > 1 ? room - Self.margin * 2 : 10_000)
        guard along == nil || (along.firstAttribute == .centerY) != vertical else { return }
        along?.isActive = false
        away?.isActive = false
        let safe = container.safeAreaLayoutGuide
        along = vertical ? bar.centerYAnchor.constraint(equalTo: safe.centerYAnchor) : bar.centerXAnchor.constraint(equalTo: safe.centerXAnchor)
        away = vertical ? bar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: Self.margin) : bar.topAnchor.constraint(equalTo: safe.topAnchor, constant: Self.margin)
        along.isActive = true
        away.isActive = true
    }

    /// The window has another size, or the bar other tools or another size of them: they fit in it.
    func resized() {
        guard drag == nil else { return }
        arrange(vertical: placement == .left)
    }

    /// How the bar looks and what is on it.
    func setLook(_ look: MarkupBar.Look) {
        guard look != bar.look else { return }
        let thickness = bar.thickness
        bar.look = look
        resized()
        if thickness != bar.thickness { onTopTaken?(isShown && placement == .top, isShown) }
        // Changed in the settings while it is tucked away: it shows what it looks like now.
        used()
    }

    func place(_ new: MarkupBarPlacement, animated: Bool) {
        guard new != placement else { return }
        guard animated, isShown, drag == nil else {
            placement = new
            arrange(vertical: new == .left)
            settle(tucked: isTucked)
            onTopTaken?(isShown && new == .top, false)
            return
        }
        // Chosen in the settings: it leaves one side and comes in at the other.
        slide(out: true) { [weak self] in
            guard let self else { return }
            self.place(new, animated: false)
            self.isTucked = false
            self.slide(out: false)
            self.used()
        }
    }

    private func settle(tucked: Bool) {
        stopGliding()
        along.constant = 0
        away.constant = tucked ? -Self.margin * 4 : Self.margin
    }

    // MARK: Shown and hidden

    func show(_ shown: Bool, animated: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        isTucked = false
        onTopTaken?(shown && placement == .top, animated)
        if animated { slide(out: !shown) } else {
            changes += 1
            settle(tucked: false)
            bar.alphaValue = 1
            bar.isHidden = !shown
        }
        shown ? used() : stopWaiting()
    }

    /// The bar springs in from its side of the window, or goes out to it, as it fades.
    private func slide(out: Bool, then finish: (@MainActor () -> Void)? = nil) {
        changes += 1
        let change = changes
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !out {
            if bar.isHidden {
                bar.alphaValue = 0
                settle(tucked: !still)
                bar.isHidden = false
                container.layoutSubtreeIfNeeded()
            }
            if still { settle(tucked: false) } else { glide(with: .arriving) }
        } else {
            stopGliding()
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = still ? 0.15 : out ? 0.3 : 0.22
            context.timingFunction = out ? Self.easeInOut : CAMediaTimingFunction(name: .easeOut)
            bar.animator().alphaValue = out ? 0 : 1
            if out, !still { away.animator().constant = -Self.margin * 4 }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, change == self.changes else { return }
                if out { self.bar.isHidden = true }
                finish?()
            }
        })
    }

    // MARK: Springs

    /// From where it is now (moving at `speed`, points a second) to its place, a little past it and back.
    private func glide(with spring: MarkupSpring, speed: (along: CGFloat, away: CGFloat) = (0, 0)) {
        let from = (along: Double(along.constant), away: Double(away.constant - Self.margin))
        start(spring, along: (from.along, Double(speed.along)), away: (from.away, Double(speed.away)))
    }

    private func start(_ spring: MarkupSpring, along: (from: Double, speed: Double), away: (from: Double, speed: Double)) {
        let now = CACurrentMediaTime()
        let time = max(spring.duration(from: along.from, velocity: along.speed), spring.duration(from: away.from, velocity: away.speed))
        glide = (spring, along, away, now, now + time)
        guard link == nil else { return }
        link = container.displayLink(target: self, selector: #selector(step(_:)))
        link?.add(to: .main, forMode: .common)
    }

    private func stopGliding() {
        glide = nil
        link?.invalidate()
        link = nil
    }

    /// How far it still is from where it is going.
    private func leftToGo() -> (along: CGFloat, away: CGFloat) {
        guard let glide else { return (0, 0) }
        let time = CACurrentMediaTime() - glide.since
        return (CGFloat(glide.spring.offset(from: glide.along.from, velocity: glide.along.speed, after: time)),
                CGFloat(glide.spring.offset(from: glide.away.from, velocity: glide.away.speed, after: time)))
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let glide else { return stopGliding() }
        if CACurrentMediaTime() >= glide.until { stopGliding() }
        if drag != nil { return follow(pointer) }
        let rest = leftToGo()
        along.constant = rest.along
        away.constant = Self.margin + rest.away
    }

    // MARK: Tucked away while it is not used

    /// Something was done with the bar: it stays for a while.
    func used() {
        wasUsed = true
        untuck()
        wait(idle)
    }

    /// While a menu of the bar's is open it does not go.
    func hold(_ work: () -> Void) {
        isHeld = true
        work()
        isHeld = false
        used()
    }

    private func stopWaiting() {
        waiting?.cancel()
        waiting = nil
    }

    private func wait(_ time: Duration) {
        stopWaiting()
        guard autoHides, isShown, !isPointerNear else { return }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: time)
            guard !Task.isCancelled else { return }
            self?.tuck()
        }
    }

    private func tuck() {
        // VoiceOver has no pointer to bring the bar back with.
        guard autoHides, isShown, !isTucked, !isHeld, drag == nil, !isPointerNear, !NSWorkspace.shared.isVoiceOverEnabled else { return }
        isTucked = true
        slide(out: true)
    }

    private func untuck() {
        guard isTucked else { return }
        isTucked = false
        if isShown { slide(out: false) }
    }

    /// The pointer over the pages: on the bar (or at its edge, while it is away) the bar stays.
    private func pointer(at point: NSPoint?) {
        guard autoHides, isShown, drag == nil else { return }
        let near = point.map { point in
            if !isTucked { return bar.frame.insetBy(dx: -6, dy: -6).contains(point) || isAtEdge(point) }
            return isAtEdge(point)
        } ?? false
        guard near != isPointerNear else { return }
        isPointerNear = near
        if near, isTucked {
            // Not for a pointer on its way to the toolbar: one that stays a moment.
            stopWaiting()
            waiting = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(110))
                guard !Task.isCancelled, let self, self.isPointerNear else { return }
                self.wasUsed = false
                self.untuck()
            }
        } else if near {
            stopWaiting()
        } else {
            isTucked ? stopWaiting() : wait(wasUsed ? idle : Self.glance)
        }
    }

    private func isAtEdge(_ point: NSPoint) -> Bool {
        let area = self.area
        guard area.contains(point) else { return false }
        return placement == .top ? area.maxY - point.y < Self.edge : point.x - area.minX < Self.edge
    }

    override func mouseMoved(with event: NSEvent) { pointer(at: container.convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { pointer(at: container.convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { pointer(at: nil) }

    // MARK: Dragged to the other side

    /// Follows the pointer, lying the way it will where it is, over a faint slot in the page that shows its place. Let go,
    /// it springs into it: near the left or the top that is there, anywhere else where it came from.
    private func dragged(_ phase: MarkupBar.DragPhase, _ windowPoint: NSPoint) {
        let point = container.convert(windowPoint, from: nil)
        pointer = point
        switch phase {
        case .began:
            changes += 1
            stopWaiting()
            stopGliding()
            let frame = bar.frame
            drag = bar.isVertical ? (frame.maxY - point.y, point.x - frame.minX, point.x - frame.minX, placement)
                : (point.x - frame.minX, frame.maxY - point.y, point.x - frame.minX, placement)
            trail = []
            bar.isLifted = true
            slot.show(slotFrame(at: placement), moves: false)
        case .moved:
            guard var drag else { return }
            let area = self.area, now = CACurrentMediaTime()
            trail = trail.filter { now - $0.time < 0.08 } + [(now, point)]
            let target = MarkupBarPlacement.near(CGPoint(x: point.x - area.minX, y: area.maxY - point.y), barLeft: point.x - drag.left - area.minX,
                                                 in: area.size, now: drag.target)
            let place = target ?? placement, vertical = place == .left, changed = place != (drag.target ?? placement)
            drag.target = target
            self.drag = drag
            if vertical != bar.isVertical {
                let before = NSPoint(x: bar.frame.midX, y: bar.frame.midY)
                stopGliding()
                arrange(vertical: vertical)
                // Held near its end, it is still held there after it has turned.
                self.drag?.along = min(drag.along, bar.length - 8)
                follow(point)
                container.layoutSubtreeIfNeeded()
                if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    // It swings round to the pointer rather than being there at once.
                    let off = NSPoint(x: (before.x - bar.frame.midX) * 0.35, y: (before.y - bar.frame.midY) * 0.35)
                    start(.turning, along: (Double(vertical ? -off.y : off.x), 0), away: (Double(vertical ? off.x : -off.y), 0))
                }
                bar.alphaValue = 0.2
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.24
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    bar.animator().alphaValue = 1
                }
            }
            if changed { slot.show(slotFrame(at: place), moves: place != placement) }
            follow(point)
        case .ended:
            guard let ended = drag else { return }
            let target = ended.target ?? placement
            follow(point)
            drag = nil
            stopGliding()
            let moved = target != placement
            placement = target
            arrange(vertical: target == .left)
            slot.hide()
            bar.isLifted = false
            bar.alphaValue = 1
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { settle(tucked: false) } else {
                // It goes on the way it was thrown, and is pulled into its place.
                let speed = self.speed
                glide(with: .landing, speed: bar.isVertical ? (-speed.y, speed.x) : (speed.x, -speed.y))
            }
            if moved {
                onTopTaken?(target == .top, true)
                onPlacement?(target)
            }
            isPointerNear = false
            used()
        }
    }

    /// The pointer's, over its last moments.
    private var speed: NSPoint {
        let now = CACurrentMediaTime()
        guard let first = trail.first(where: { now - $0.time < 0.1 }), let last = trail.last, last.time - first.time > 0.012 else { return .zero }
        let time = last.time - first.time
        func limited(_ value: CGFloat) -> CGFloat { min(max(value, -1600), 1600) }
        return NSPoint(x: limited((last.point.x - first.point.x) / time), y: limited((last.point.y - first.point.y) / time))
    }

    private func follow(_ point: NSPoint) {
        guard let drag else { return }
        let area = self.area, length = bar.length, rest = leftToGo()
        if bar.isVertical {
            away.constant = point.x - drag.across - area.minX + rest.away
            along.constant = area.midY - (point.y + drag.along - length / 2) + rest.along
        } else {
            along.constant = point.x - drag.along + length / 2 - area.midX + rest.along
            away.constant = area.maxY - (point.y + drag.across) + rest.away
        }
    }

    private func slotFrame(at place: MarkupBarPlacement) -> NSRect {
        let area = self.area, length = bar.length, thickness = bar.thickness
        return place == .top
            ? NSRect(x: area.midX - length / 2, y: area.maxY - Self.margin - thickness, width: length, height: thickness)
            : NSRect(x: area.minX + Self.margin, y: area.midY - length / 2, width: thickness, height: length)
    }
}

/// Where the bar goes when it is let go: a shallow, colourless hollow the shape of the bar, as if it had lain in the page
/// there. It is fainter at the place the bar came from than where it would move to.
final class MarkupSlot: NSView {
    private let hollow = CALayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        // Grey on the paper, and still to be seen on the dark around the pages.
        hollow.backgroundColor = NSColor(white: 0.5, alpha: 0.15).cgColor
        hollow.borderColor = NSColor(white: 0.5, alpha: 0.2).cgColor
        hollow.borderWidth = 0.5
        layer?.addSublayer(hollow)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var changes = 0

    func show(_ place: NSRect, moves: Bool) {
        changes += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isHidden = false
        // A little smaller than the bar, which covers it when it is there.
        frame = place.insetBy(dx: 2, dy: 2)
        hollow.frame = NSRect(origin: .zero, size: frame.size)
        hollow.cornerRadius = min(frame.width, frame.height) / 2
        hollow.opacity = moves ? 1 : 0.7
        CATransaction.commit()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = 0.22
        hollow.add(fade, forKey: "opacity")
        guard moves, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        // It opens along the side it is at.
        let open = CASpringAnimation(keyPath: "transform")
        open.fromValue = CATransform3DMakeScale(frame.width > frame.height ? 0.86 : 0.8, frame.width > frame.height ? 0.8 : 0.86, 1)
        open.stiffness = 320
        open.damping = 26
        open.duration = open.settlingDuration
        hollow.add(open, forKey: "open")
    }

    func hide() {
        changes += 1
        let change = changes
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { if let self, self.changes == change { self.isHidden = true } }
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = hollow.presentation()?.opacity ?? hollow.opacity
        fade.duration = 0.25
        hollow.opacity = 0
        hollow.add(fade, forKey: "opacity")
        CATransaction.commit()
    }
}
