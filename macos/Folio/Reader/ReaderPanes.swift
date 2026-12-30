import AppKit
import Observation

/// How the user last left the reader's panes: the next paper opens like that, except that its right panel is always closed
/// at first (as on Windows). Papers already open keep theirs.
struct ReaderPanes: Codable, Equatable {
    var sidebarOpen = true
    var sidebarWidth: Double?
    var panelWidth: Double?

    private static let key = "readerPanes"
    /// What AppKit saved until 2.3: "x, y, width, height, hidden, …" for each pane.
    private static let oldKey = "NSSplitView Subview Frames FolioReaderSplit"

    static var saved: ReaderPanes {
        guard UserDefaults.keepsLayout else { return ReaderPanes() }
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: key), let panes = try? JSONDecoder().decode(ReaderPanes.self, from: data) { return panes }
        return ReaderPanes(appKit: defaults.stringArray(forKey: oldKey) ?? [])
    }

    static func update(_ change: (inout ReaderPanes) -> Void) {
        guard UserDefaults.keepsLayout else { return }
        let before = saved
        var panes = before
        change(&panes)
        guard panes != before, let data = try? JSONEncoder().encode(panes) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

extension ReaderPanes {
    /// The layout of an earlier version.
    init(appKit frames: [String]) {
        self.init()
        guard frames.count == 3 else { return }
        let panes = frames.map { $0.components(separatedBy: ", ") }
        guard panes.allSatisfy({ $0.count >= 5 }) else { return }
        sidebarOpen = panes[0][4] != "YES"
        if let width = Double(panes[0][2]), width > 0 { sidebarWidth = width }
        if let width = Double(panes[2][2]), width > 0 { panelWidth = width }
    }
}

/// How much of the right panel's header fits over it.
@Observable
final class ReaderPanelHeader {
    /// No room for 在标签页中打开: it is in the notes' menu.
    private(set) var narrow = false
    /// The chat's buttons as one menu.
    private(set) var narrowForChat = false
    /// For the name of the document shown.
    private(set) var titleWidth: CGFloat = 60

    var chatActionsWidth: CGFloat { narrowForChat ? 34 : 106 }

    func fit(_ width: CGFloat) {
        let narrow = width < 300, narrowForChat = width < 330
        // Beside it: the tabs (words, or symbols below 350), its arrow, 在标签页中打开 and the panel's two buttons.
        let titleWidth = max(36, (width - (width < 350 ? 270 : 330)) / 8 * 8)
        if self.narrow != narrow { self.narrow = narrow }
        if self.narrowForChat != narrowForChat { self.narrowForChat = narrowForChat }
        if self.titleWidth != titleWidth { self.titleWidth = titleWidth }
    }
}
