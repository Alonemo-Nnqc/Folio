import AppKit
import Testing

/// Windows and sheets on a 1440 × 900 screen with the Dock at the bottom.
struct WindowFitTests {
    let screen = NSRect(x: 0, y: 70, width: 1440, height: 805)

    @Test func aWindowIsNoLargerThanTheScreen() {
        #expect(WindowFit.size(NSSize(width: 1200, height: 860), in: screen) == NSSize(width: 1200, height: 805))
        #expect(WindowFit.size(NSSize(width: 900, height: 600), in: screen) == NSSize(width: 900, height: 600))
    }

    @Test func aFrameFromAnotherScreenComesBack() {
        let kept = WindowFit.frame(NSRect(x: 100, y: 120, width: 900, height: 600), in: screen)
        #expect(kept == NSRect(x: 100, y: 120, width: 900, height: 600))
        // A larger screen's, with its lower half under this one's edge.
        let large = WindowFit.frame(NSRect(x: 900, y: -300, width: 1600, height: 1000), in: screen)
        #expect(large == NSRect(x: 0, y: 70, width: 1440, height: 805))
        let gone = WindowFit.frame(NSRect(x: 2000, y: 1200, width: 900, height: 600), in: screen)
        #expect(screen.contains(gone) && gone.size == NSSize(width: 900, height: 600))
    }

    @Test func aSheetEndsOnTheScreen() {
        for top in stride(from: 875.0, through: 200, by: -45) {
            let height = WindowFit.sheetHeight(top: top, in: screen)
            #expect(height <= WindowFit.tallestSheet && height >= 480)
            let window = NSRect(x: 0, y: top - 700, width: 1200, height: 740), sheet = NSRect(x: 0, y: top - height, width: 520, height: height)
            let up = WindowFit.lift(window: window, sheet: sheet, in: screen)
            #expect(sheet.minY + up >= screen.minY)
            #expect(window.maxY + up <= max(screen.maxY, window.maxY))
        }
    }

    @Test func aWindowWithRoomForItsSheetStays() {
        #expect(WindowFit.lift(window: NSRect(x: 0, y: 200, width: 1200, height: 600), sheet: NSRect(x: 0, y: 150, width: 520, height: 600), in: screen) == 0)
    }
}
