import AppKit
import Testing

struct ReaderPanesTests {
    /// What 2.3 saved.
    @Test func earlierLayout() {
        let panes = ReaderPanes(appKit: ["0, 0, 236, 899, NO, NO", "237, 0, 1225, 899, NO, NO", "1463, 0, 480, 899, NO, NO"])
        #expect(panes == ReaderPanes(sidebarOpen: true, sidebarWidth: 236, panelWidth: 480))
        #expect(!ReaderPanes(appKit: ["0, 0, 200, 899, YES, NO", "0, 0, 900, 899, NO, NO", "900, 0, 300, 899, YES, NO"]).sidebarOpen)
    }

    @Test func nothingOrNonsenseSaved() {
        #expect(ReaderPanes(appKit: []) == ReaderPanes())
        #expect(ReaderPanes(appKit: ["a", "b", "c"]) == ReaderPanes())
        #expect(ReaderPanes().sidebarOpen)
    }

    /// 在标签页中打开 and the chat's buttons fold as the panel narrows; the name of the document always has some room.
    @MainActor @Test func panelHeader() {
        let header = ReaderPanelHeader()
        header.fit(260)
        #expect(header.narrow && header.narrowForChat && header.titleWidth >= 36 && header.chatActionsWidth == 34)
        header.fit(480)
        #expect(!header.narrow && !header.narrowForChat && header.titleWidth > 100 && header.chatActionsWidth == 106)
    }
}
