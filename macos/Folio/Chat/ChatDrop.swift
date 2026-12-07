import AppKit
import FolioChat

/// Library rows and sidebar groups dragged into a chat (CHAT-18) join it as context. The panel's web view and message
/// box would take the drag themselves (a row carries its PDF's file URL too), so they ask this first.
@MainActor
final class ChatDrop {
    weak var controller: ChatController?

    init(controller: ChatController) { self.controller = controller }

    static let types: [NSPasteboard.PasteboardType] = [.folioItem, .folioGroup]

    /// What the drag would add: its papers and groups that the chat does not have yet.
    func items(on pasteboard: NSPasteboard) -> [ChatContextItem] {
        guard let controller, let session = controller.session else { return [] }
        let model = controller.model
        var items = ItemPasteboard.draggedItems(pasteboard).compactMap { controller.paperItem($0.itemId) }
        for entry in pasteboard.pasteboardItems ?? [] {
            if let id = entry.string(forType: .folioGroup), let group = model.snapshot.groupsById[id] {
                items.append(ChatContextItem(kind: .group, ref: id, label: group.name))
            }
        }
        let present = Set(session.context.map(\.id))
        var seen = Set<String>()
        return items.filter { !present.contains($0.id) && seen.insert($0.id).inserted }
    }

    func accepts(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: Self.types) != nil
    }

    func targeted(_ on: Bool) {
        guard controller?.dropTargeted != on else { return }
        controller?.dropTargeted = on
    }

    /// Adds what was dropped; a drag of what the chat already has is taken without a change.
    func perform(_ pasteboard: NSPasteboard) -> Bool {
        targeted(false)
        guard accepts(pasteboard), let controller else { return false }
        let items = items(on: pasteboard)
        if !items.isEmpty {
            controller.add(items)
            controller.focusRequest += 1
        }
        return true
    }
}

/// An AppKit view of the chat panel that lets library drags through to `ChatDrop` before handling drags itself.
@MainActor
protocol ChatDropForwarding: NSView {
    var chatDrop: ChatDrop? { get }
}

extension ChatDropForwarding {
    func registerChatDrops() {
        registerForDraggedTypes(Array(Set(registeredDraggedTypes + ChatDrop.types)))
    }

    /// `.copy` when the drag is the chat's; nil: the view's own handling.
    func chatDragOperation(_ sender: any NSDraggingInfo) -> NSDragOperation? {
        guard let chatDrop, chatDrop.accepts(sender.draggingPasteboard) else { return nil }
        chatDrop.targeted(true)
        return .copy
    }
}
