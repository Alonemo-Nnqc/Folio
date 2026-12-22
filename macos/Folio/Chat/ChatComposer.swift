import AppKit
import SwiftUI

/// The message box (CHAT-04): Return sends, ⇧Return or ⌥Return starts a new line, an input method's composition is
/// never sent half-way; it grows with its text up to `maxLines`. ↑ and ↓ move through the "/" and "@" lists while
/// they are open.
struct ChatComposer: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String
    var focusRequest: Int
    var maxLines = 10
    /// The interface's body size.
    static let fontSize: CGFloat = 13
    static let minLines: CGFloat = 2
    /// Return: true when the composer handled it (sent, or picked from a list).
    var onReturn: () -> Bool
    /// ↑ / ↓ while a list is open: true when handled.
    var onArrow: (_ up: Bool) -> Bool = { _ in false }
    var onEscape: () -> Bool = { false }
    /// Where the caret stands (UTF-16), while a "@" is about; else nil.
    var onCaret: (Int?) -> Void = { _ in }
    /// Library rows and groups dropped on the box join the chat instead of their file paths going into the text.
    var drop: ChatDrop? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = ComposerScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let view = ComposerTextView()
        view.delegate = context.coordinator
        view.coordinator = context.coordinator
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = .systemFont(ofSize: ChatComposer.fontSize)
        view.textContainerInset = NSSize(width: 0, height: 4)
        view.textContainer?.lineFragmentPadding = 2
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.placeholder = placeholder
        view.setAccessibilityIdentifier("chatComposer")
        view.chatDrop = drop
        view.registerChatDrops()
        view.setAccessibilityLabel(placeholder)
        view.string = text
        scroll.documentView = view
        context.coordinator.textView = view
        DispatchQueue.main.async { context.coordinator.measure() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? ComposerTextView else { return }
        view.chatDrop = drop
        if view.string != text, !view.hasMarkedText() {
            // As an edit of its own: ⌘Z brings back a message just sent, and earlier edits still fit the text they undo.
            // Only what differs, so the caret stays where the change was made (a paper chosen for a "@" in the middle).
            let old = view.string
            let start = zip(old, text).prefix { $0 == $1 }.count
            let end = zip(old.dropFirst(start).reversed(), text.dropFirst(start).reversed()).prefix { $0 == $1 }.count
            view.breakUndoCoalescing()
            view.insertText(String(text.dropFirst(start).dropLast(end)),
                            replacementRange: NSRange(old.index(old.startIndex, offsetBy: start)..<old.index(old.endIndex, offsetBy: -end), in: old))
            view.breakUndoCoalescing()
            context.coordinator.measure()
        }
        if view.placeholder != placeholder {
            view.placeholder = placeholder
            view.needsDisplay = true
        }
        if context.coordinator.focused != focusRequest {
            context.coordinator.focused = focusRequest
            DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatComposer
        weak var textView: ComposerTextView?
        var focused: Int

        init(_ parent: ChatComposer) {
            self.parent = parent
            focused = parent.focusRequest
        }

        func textDidChange(_ notification: Notification) {
            guard let view = textView else { return }
            if parent.text != view.string { parent.text = view.string }
            measure()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = textView else { return }
            let caret = view.string.contains("@") ? view.selectedRange().upperBound : nil
            guard caret != self.caret else { return }
            self.caret = caret
            // (A change made while SwiftUI updates the box would be lost.)
            DispatchQueue.main.async { [weak self] in self?.parent.onCaret(caret) }
        }

        private var caret: Int?

        func measure() {
            guard let view = textView, let manager = view.layoutManager, let container = view.textContainer else { return }
            manager.ensureLayout(for: container)
            let line = (view.font ?? .systemFont(ofSize: ChatComposer.fontSize)).boundingRectForFont.height
            let used = manager.usedRect(for: container).height + view.textContainerInset.height * 2
            // Two lines at least, so the box reads as a place to write.
            let height = min(max(used, line * ChatComposer.minLines + view.textContainerInset.height * 2), line * CGFloat(parent.maxLines) + 8)
            if abs(parent.height - height) > 0.5 { parent.height = height }
            // The text view fills the box even while empty: the I-beam and a click work anywhere in it.
            if let scroll = view.enclosingScrollView { view.minSize = NSSize(width: 0, height: max(scroll.contentSize.height, height)) }
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                // The input method is still composing: Return confirms its text.
                if textView.hasMarkedText() { return false }
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                if flags.contains(.shift) || flags.contains(.option) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                return parent.onReturn()
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            case #selector(NSResponder.moveUp(_:)):
                return parent.onArrow(true)
            case #selector(NSResponder.moveDown(_:)):
                return parent.onArrow(false)
            case #selector(NSResponder.cancelOperation(_:)):
                return parent.onEscape()
            default:
                return false
            }
        }
    }
}

/// The box around the text: an I-beam all over it, and a click below the text puts the caret at its end.
final class ComposerScrollView: NSScrollView {
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
    }

    override func mouseDown(with event: NSEvent) {
        guard let view = documentView as? NSTextView else { return super.mouseDown(with: event) }
        window?.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
    }
}

/// A text view that draws its placeholder while empty.
final class ComposerTextView: NSTextView, ChatDropForwarding {
    var placeholder = ""
    var chatDrop: ChatDrop?

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        chatDragOperation(sender) ?? super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        chatDragOperation(sender) ?? super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        chatDrop?.targeted(false)
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        chatDrop?.accepts(sender.draggingPasteboard) == true || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let chatDrop, chatDrop.accepts(sender.draggingPasteboard) { return chatDrop.perform(sender.draggingPasteboard) }
        return super.performDragOperation(sender)
    }
    weak var coordinator: ChatComposer.Coordinator?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText() else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? .systemFont(ofSize: ChatComposer.fontSize), .foregroundColor: NSColor.placeholderTextColor]
        let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0), y: textContainerInset.height)
        (placeholder as NSString).draw(at: origin, withAttributes: attributes)
    }

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: .iBeam)
    }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    /// Pasted text arrives plain.
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
}
