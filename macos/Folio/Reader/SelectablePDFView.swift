import AppKit
import FolioTranslate
import PDFKit

/// A PDF view whose text is selected the way it is read: line by line down the column the drag began in, every line one box
/// of the same height (`SelectionLayout`). PDFKit's own selection follows an order of its own, jumps between columns, and is
/// as high as whatever its fonts say; it is only used where the page has no text to lay out.
class SelectablePDFView: PDFView {
    /// Sharp annotations and the selection, over each page.
    let overlays = AnnotationOverlays()
    private(set) lazy var selection = TextSelection(view: self)

    /// The press being followed: where it was, the link under it, and whether the pointer has moved since.
    private var press: (event: NSEvent, link: PDFAnnotation?, moved: Bool)?
    /// PDFKit follows this drag.
    private var isPDFKitDrag = false
    private var scrolling: Timer?
    private var latestDrag: NSEvent?
    var onSelectionChanged: () -> Void = {}

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pageOverlayViewProvider = overlays
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: name, object: nil)
        }
        // Not an override of `document`: PDFKit also reads it off the main thread, where one of ours would end the app.
        NotificationCenter.default.addObserver(self, selector: #selector(forgetText), name: .PDFViewDocumentChanged, object: self)
    }

    /// Selected words are grey in a window that is not in front.
    @objc private func windowChanged(_ notification: Notification) {
        if notification.object as? NSWindow === window, !selection.isEmpty { overlays.refreshSelection() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

    /// The document or one of its pages changed: its text is read again.
    @objc func forgetText() {
        selection.forget()
        overlays.refreshSelection()
    }

    // MARK: What is selected

    var hasSelectedText: Bool { !selection.isEmpty || !(currentSelection?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The words selected and their boxes.
    var selectedText: SelectedText? { selection.isEmpty ? SelectedText(currentSelection) : selection.selected }

    /// The selection was changed: it is drawn, and PDFKit has none of its own beside it.
    private func selectionChanged() {
        if currentSelection != nil { super.clearSelection() }
        overlays.refreshSelection()
        onSelectionChanged()
    }

    override func clearSelection() {
        selection.clear()
        super.clearSelection()
        overlays.refreshSelection()
        onSelectionChanged()
    }

    override func selectAll(_ sender: Any?) {
        selection.selectAll()
        guard selection.isEmpty else { return selectionChanged() }
        super.selectAll(sender)
    }

    /// Selects some text and shows it.
    func select(_ range: Range<SelectionLayout.Place>, on page: PDFPage) {
        selection.select(range, on: page)
        selectionChanged()
        shareSelection()
        scrollSelectionToVisible(nil)
    }

    /// Selects what PDFKit found (a search hit) and shows it.
    func select(_ found: PDFSelection) {
        let shown = found.copy() as! PDFSelection
        if selection.select(found) {
            shown.color = .clear
            overlays.refreshSelection()
        } else {
            selection.clear()
            shown.color = nil
        }
        setCurrentSelection(shown, animate: true)
        scrollSelectionToVisible(nil)
    }

    /// PDFKit gets the same words, unseen: VoiceOver and apps that read the selected text ask it for them, and it enables 拷贝.
    private func shareSelection() {
        guard let same = selection.forPDFKit else { return }
        same.color = .clear
        setCurrentSelection(same, animate: false)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) { beginSelecting(with: event) }

    /// A press on the page that is not for anything on it: words are selected from here, or a link is followed.
    func beginSelecting(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let hit = page(for: point, nearest: false).flatMap { $0.annotation(at: convert(point, to: $0)) }
        window?.makeFirstResponder(self)
        // A field of a form is PDFKit's.
        if let hit, hit.type == "Widget" { return passToPDFKit(event) }
        let unit: SelectionLayout.Unit = event.clickCount >= 3 ? .line : event.clickCount == 2 ? .word : .letter
        if event.modifierFlags.contains(.shift), !selection.isEmpty {
            selection.extend(to: point)
        } else if unit != .letter, !selection.isNearText(point) {
            selection.clear()
        } else if !selection.begin(at: point, unit: unit) {
            // Nothing of its own to select (a scan that was not recognised, text set from top to bottom).
            selection.clear()
            overlays.refreshSelection()
            return passToPDFKit(event)
        }
        press = (event, hit?.type == "Link" ? hit : nil, false)
        selectionChanged()
    }

    private func passToPDFKit(_ event: NSEvent) {
        isPDFKitDrag = true
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if isPDFKitDrag { return super.mouseDragged(with: event) }
        guard let press else { return }
        let from = press.event.locationInWindow, to = event.locationInWindow
        // A hand that shook during a click has not selected anything.
        guard press.moved || hypot(to.x - from.x, to.y - from.y) >= 3 else { return }
        self.press?.moved = true
        latestDrag = event
        follow(event)
        if scrolling == nil {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrollWhileSelecting() }
            }
            RunLoop.main.add(timer, forMode: .common)
            scrolling = timer
        }
    }

    private func follow(_ event: NSEvent) {
        let before = selection.version
        selection.extend(to: convert(event.locationInWindow, from: nil))
        if selection.version != before { overlays.refreshSelection() }
    }

    /// The pointer is held outside the page's view: it scrolls on, faster the further away.
    private func scrollWhileSelecting() {
        guard let event = latestDrag, let documentView, let clip = documentView.enclosingScrollView?.contentView,
              !clip.bounds.contains(clip.convert(event.locationInWindow, from: nil)) else { return }
        if documentView.autoscroll(with: event) { follow(event) }
    }

    override func mouseUp(with event: NSEvent) {
        if isPDFKitDrag {
            isPDFKitDrag = false
            super.mouseUp(with: event)
            if hasSelectedText { finishedSelecting() }
            return
        }
        scrolling?.invalidate()
        (scrolling, latestDrag) = (nil, nil)
        guard let press else { return }
        self.press = nil
        if let link = press.link, !press.moved, press.event.clickCount == 1, !press.event.modifierFlags.contains(.shift) { return follow(link) }
        guard !selection.isEmpty else { return }
        finishedSelecting()
    }

    private func follow(_ link: PDFAnnotation) {
        clearSelection()
        if let action = link.action { perform(action) } else if let destination = link.destination { go(to: destination) }
    }

    /// The button was released over some selected words.
    func finishedSelecting() {
        // Not in the way of what happens next (a second click, the translate button).
        let version = selection.version
        DispatchQueue.main.async { [weak self] in
            guard let self, self.selection.version == version, !self.selection.isEmpty else { return }
            self.shareSelection()
        }
    }

    // MARK: Keyboard, the pasteboard and services

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        let directions: [UInt16: SelectionLayout.Direction] = [123: .left, 124: .right, 125: .down, 126: .up]
        if modifiers == .shift, let direction = directions[event.keyCode], !selection.isEmpty {
            selection.step(direction)
            selectionChanged()
            return finishedSelecting()
        }
        super.keyDown(with: event)
    }

    override func copy(_ sender: Any?) {
        guard !selection.isEmpty, document?.allowsCopying != false, let lines = selection.selected?.lines else { return super.copy(sender) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines, forType: .string)
    }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if sendType == .string, returnType == nil, !selection.isEmpty { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    @objc func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let text = selectedText?.text else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
}
