#if DEBUG
import AppKit

/// `-FolioSheetSelfTest <log>`: every sheet of the library and of the settings, opened over a window low on the screen:
/// all of it is on the screen, and dragging its ground moves it.
enum SheetSelfTest {
    static func run(model: AppModel, log: String) {
        Task { @MainActor in
            var lines: [String] = []
            func check(_ ok: Bool, _ what: String) {
                lines.append((ok ? "ok   " : "FAIL ") + what)
                try? (lines.joined(separator: "\n") + "\n").write(toFile: log, atomically: true, encoding: .utf8)
            }
            func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
            await pause(1.5)
            guard let window = AppDelegate.shared.libraryWindowController.window, let visible = window.screen?.visibleFrame else { return check(false, "a window on a screen") }
            /// `window` near the lower edge of the screen, no taller than it may be.
            func putLow(_ window: NSWindow) {
                window.setFrame(NSRect(x: visible.minX + 40, y: visible.minY - 220, width: 1100, height: 620), display: true)
            }
            @MainActor func judge(_ name: String, over window: NSWindow) async {
                await pause(1)
                guard let sheet = window.attachedSheet else { return check(false, "\(name) opens") }
                let frame = sheet.frame
                check(visible.insetBy(dx: 0, dy: -1).contains(frame), "\(name) is on the screen: \(Int(frame.width)) × \(Int(frame.height)), \(Int(frame.minY - visible.minY)) above the edge")
                check(window.frame.maxY <= visible.maxY + 1, "\(name): the window's title bar too")
                // Dragged by the ground near its lower left corner, up and to the right.
                let start = NSPoint(x: frame.minX + 10, y: frame.minY + 40)
                var places = [start, NSPoint(x: start.x + 60, y: start.y + 20), NSPoint(x: start.x + 60, y: start.y + 20)]
                SheetGroundView.pointer = { places.count > 1 ? places.removeFirst() : places[0] }
                defer { SheetGroundView.pointer = { NSEvent.mouseLocation } }
                func event(_ type: NSEvent.EventType) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: NSPoint(x: 10, y: 40), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                }
                guard let down = event(.leftMouseDown), let drag = event(.leftMouseDragged), let up = event(.leftMouseUp) else { return }
                NSApp.postEvent(drag, atStart: false)
                NSApp.postEvent(up, atStart: false)
                sheet.sendEvent(down)
                await pause(0.1)
                check(abs(sheet.frame.minX - frame.minX - 60) < 1, "\(name) is dragged by its ground: \(Int(sheet.frame.minX - frame.minX)), \(Int(sheet.frame.minY - frame.minY))")
            }
            let item = model.snapshot.items.values.first { item in model.defaultFile(of: item.id)?.fileName.hasSuffix(".pdf") == true }
            let file = item.flatMap { model.defaultFile(of: $0.id) }
            var sheets: [(String, AppModel.ActiveSheet)] = [("通过标识符添加", .identifierAdd), ("从 Zotero 导入", .zoteroImport), ("打包导出", .packageExport), ("新建标签", .tagEditor(tagId: nil, applyTo: []))]
            if let item, let file { sheets += [("手动匹配", .manualMatch(itemId: item.id)), ("翻译全文", .translate(fileIds: [file.id]))] }
            for (name, sheet) in sheets {
                putLow(window)
                model.activeSheet = sheet
                await judge(name, over: window)
                model.activeSheet = nil
                await pause(0.6)
            }
            // The sheets SwiftUI opens over the settings.
            AppDelegate.shared.showSettings(nil)
            guard let settings = AppDelegate.shared.settingsWindow?.window else { return check(false, "the settings open") }
            check(visible.contains(settings.frame), "the settings are on the screen: \(Int(settings.frame.width)) × \(Int(settings.frame.height))")
            // With -FolioPreviewGlossary YES 翻译 opens 术语表 ▸ 管理….
            settings.setFrameOrigin(NSPoint(x: visible.minX + 40, y: visible.minY - 400))
            AppDelegate.shared.settingsWindow?.select(pane: "translation")
            await pause(1)
            if settings.attachedSheet != nil { await judge("术语表", over: settings) }
            settings.close()
            // A menu's own glass, with the settings' grey under its items in the dark.
            nonisolated(unsafe) let menu = NSMenu()
            let sub = NSMenuItem(title: "标签", action: nil, keyEquivalent: "")
            ["打开", "翻译全文…"].forEach { menu.addItem(withTitle: $0, action: #selector(NSText.copy(_:)), keyEquivalent: "") }
            sub.submenu = NSMenu()
            sub.submenu?.addItem(withTitle: "必读", action: nil, keyEquivalent: "")
            menu.addItem(sub)
            var grounds = -1
            let look = Timer(timeInterval: 0.5, repeats: false) { _ in
                MainActor.assumeIsolated {
                    let menus = NSApp.windows.filter { $0.isVisible && $0.level == .popUpMenu }
                    grounds = menus.filter { $0.contentView?.subviews.first is SubwindowGround.Ground }.count
                    menu.cancelTracking()
                }
            }
            RunLoop.main.add(look, forMode: .common)
            menu.popUp(positioning: nil, at: NSPoint(x: visible.maxX - 260, y: visible.minY + 200), in: nil)
            if #available(macOS 26, *) { check(grounds == 1, "a menu has its ground: \(grounds)") }
            lines.append("DONE \(lines.filter { $0.hasPrefix("FAIL") }.count) failed")
            check(true, "end")
        }
    }
}
#endif
