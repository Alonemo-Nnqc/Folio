import AppKit
import SwiftUI

/// What opens over a window (a sheet, a popover, a menu, an alert) has, in the dark, the settings' neutral grey under it.
/// The system's own glass and materials take on the colours of what is behind them, and of the desktop picture: next to the
/// settings each was another grey. In the light they stay the system's.
@MainActor
enum SubwindowGround {
    nonisolated static let color = NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0x30 / 255.0, green: 0x30 / 255.0, blue: 0x30 / 255.0, alpha: 1) : .clear
    }

    static func install() {
        observe(NSWindow.willBeginSheetNotification) { window in
            // The sheet is attached a moment later.
            DispatchQueue.main.async { if let sheet = window.attachedSheet { lay(in: sheet) } }
        }
        // 确定要…吗? without a window to hang in.
        observe(NSWindow.didBecomeKeyNotification) { if $0 === NSApp.modalWindow { lay(in: $0) } }
        for name in [NSWindow.didResizeNotification, NSWindow.didChangeOcclusionStateNotification] {
            observe(name) { if $0.level == .popUpMenu { layInMenu($0) } }
        }
        NotificationCenter.default.addObserver(forName: NSPopover.willShowNotification, object: nil, queue: .main) { note in
            nonisolated(unsafe) let popover = note.object as? NSPopover
            MainActor.assumeIsolated { if let popover { lay(in: popover) } }
        }
        NotificationCenter.default.addObserver(forName: NSPopover.didShowNotification, object: nil, queue: .main) { note in
            nonisolated(unsafe) let popover = note.object as? NSPopover
            MainActor.assumeIsolated { if let popover { lay(in: popover) } }
        }
    }

    private static func observe(_ name: Notification.Name, _ action: @escaping @MainActor (NSWindow) -> Void) {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
            nonisolated(unsafe) let window = note.object as? NSWindow
            MainActor.assumeIsolated { if let window { action(window) } }
        }
    }

    /// Under all that a popover shows, its arrow too (its frame cuts out the shape).
    static func lay(in popover: NSPopover) {
        guard let content = popover.contentViewController?.view, let frame = content.superview else { return }
        put(in: frame, below: content)
    }

    private static func lay(in window: NSWindow) {
        // The open and save panels are the system's, drawn by another program.
        guard !(window is NSSavePanel), let content = window.contentView, let frame = content.superview else { return }
        put(in: frame, below: content)
    }

    /// A menu's glass is a window of its own under the one with its items.
    private static func layInMenu(_ window: NSWindow) {
        guard #available(macOS 26, *), let content = window.contentView else { return }
        put(in: content, below: nil, radius: 12)
    }

    static func put(in view: NSView, below content: NSView?, radius: CGFloat = 0) {
        guard !view.subviews.contains(where: { $0 is Ground }) else { return }
        let ground = Ground(frame: view.bounds)
        ground.radius = radius
        ground.autoresizingMask = [.width, .height]
        view.addSubview(ground, positioned: .below, relativeTo: content)
    }

    final class Ground: NSView {
        var radius: CGFloat = 0
        override var wantsUpdateLayer: Bool { true }
        override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
        required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }
        override func updateLayer() {
            layer?.backgroundColor = SubwindowGround.color.cgColor
            layer?.cornerRadius = radius
            layer?.cornerCurve = .continuous
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension View {
    /// The ground of what the app itself draws over its windows: a list under what is typed, a bar, a message. In the light
    /// Liquid Glass on macOS 26, the closest earlier style before that; in the dark the settings' grey.
    func floatingGround(in shape: some InsettableShape, glass: Bool = true) -> some View { modifier(FloatingGround(shape: shape, glass: glass)) }
}

private struct FloatingGround<S: InsettableShape>: ViewModifier {
    let shape: S
    let glass: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if scheme == .dark {
            content.background(Color(nsColor: SubwindowGround.color), in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5).allowsHitTesting(false))
                .shadow(color: .black.opacity(0.3), radius: 10, y: 3)
        } else if glass, !UserDefaults.standard.bool(forKey: "FolioPreviewNoGlass"), #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape).overlay(shape.strokeBorder(.separator, lineWidth: 0.5).allowsHitTesting(false))
        }
    }
}
