#if DEBUG
import AppKit
import FolioChat
import FolioCore
import PDFKit
import SwiftUI

/// What the self-tests and the launch-argument hooks (PreviewHooks) do in a reader.
extension ReaderWindowController {
    /// Preview hook (-FolioPreviewClickTools <log>): clicks 高亮 on 标记工具栏 twice, then its colour well, and logs the
    /// tool chosen after each click, whether the bar is shown and whether the well's menu opened.
    func previewClickTools(log: String) {
        let bar = content.markupBar
        var lines: [String] = []
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
            guard let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
            lines.append("menu opened: " + menu.items.prefix(4).map(\.title).joined(separator: " | "))
            menu.perform(#selector(NSMenu.cancelTracking), with: nil, afterDelay: 0.3, inModes: [.common])
        }
        lines.append("before: \(state.tool), bar shown: \(!bar.isHidden)")
        bar.toolButtons[.highlight]?.performClick(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
            lines.append("after first click: \(state.tool), bar shown: \(!bar.isHidden)")
            bar.styleWell.performClick(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                bar.toolButtons[.highlight]?.performClick(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                    lines.append("after second click: \(state.tool)")
                    NotificationCenter.default.removeObserver(observer)
                    try? lines.joined(separator: "\n").write(toFile: log, atomically: true, encoding: .utf8)
                }
            }
        }
    }

    /// Preview hook (-FolioPreviewDragBar "x,y" from the top left of the pages, -FolioPreviewDragLog <log>): 标记工具栏 taken by
    /// its end and moved there in steps, let go unless `hold`; logs where it lies, and with 自动隐藏 on when it goes and comes back.
    func previewDragBar(to spots: [NSPoint], hold: Bool, log: String?) {
        guard let window, let container = content.markupBar.superview else { return }
        let bar = content.markupBar, dock = content.markupDock
        var lines: [String] = []
        func note(_ what: String) {
            let area = container.safeAreaRect, f = bar.frame
            lines.append("\(what): \(dock.placement.rawValue) vertical=\(bar.isVertical) x=\(Int(f.minX - area.minX)) y=\(Int(area.maxY - f.maxY)) \(Int(f.width))x\(Int(f.height)) of \(Int(area.width))x\(Int(area.height)) hidden=\(bar.isHidden) tucked=\(dock.isTucked) setting=\(model.settings.markupBarPlacement.rawValue)")
            if let log { try? lines.joined(separator: "\n").write(toFile: log, atomically: true, encoding: .utf8) }
        }
        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: container.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        Task { @MainActor in
            note("before")
            for spot in spots {
                let area = container.safeAreaRect
                let from = bar.isVertical ? NSPoint(x: bar.frame.midX, y: bar.frame.maxY - 10) : NSPoint(x: bar.frame.minX + 10, y: bar.frame.midY)
                let to = NSPoint(x: area.minX + spot.x, y: area.maxY - spot.y)
                let hit = container.hitTest(container.superview?.convert(from, from: container) ?? from)
                lines.append("grip hits the bar: \(hit === bar)")
                bar.mouseDown(with: event(.leftMouseDown, from))
                for step in 1...20 {
                    let t = CGFloat(step) / 20
                    bar.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)))
                    try? await Task.sleep(for: .milliseconds(15))
                }
                note("dragged to \(Int(spot.x)),\(Int(spot.y))")
                if hold { return }
                bar.mouseUp(with: event(.leftMouseUp, to))
                try? await Task.sleep(for: .milliseconds(700))
                note("let go")
            }
            guard model.settings.markupBarAutoHide else { return }
            try? await Task.sleep(for: .seconds(9))
            note("unused")
            let area = container.safeAreaRect
            dock.mouseMoved(with: event(.mouseMoved, dock.placement == .top ? NSPoint(x: area.midX, y: area.maxY - 8) : NSPoint(x: area.minX + 10, y: area.midY)))
            try? await Task.sleep(for: .seconds(1))
            note("pointer at the edge")
            dock.mouseMoved(with: event(.mouseMoved, NSPoint(x: area.midX, y: area.midY)))
            try? await Task.sleep(for: .seconds(3))
            note("pointer away")
        }
    }

    /// Preview hook (-FolioPreviewTool <key>): that tool chosen, as from its shortcut.
    func previewChooseTool(_ key: String) {
        if let tool = AnnotationTool.allCases.first(where: { $0.key == key }) { choose(tool, toggles: false) }
    }

    /// -FolioPreviewAnnotations: the reader's annotations as they look, on the cloned library's paper — markup in
    /// several colours over `phrases` (page 1), a written note and a text box, then `open` (note / text) being written.
    func previewAnnotations(open: String) {
        guard let document = pdfView.document, let page = document.page(at: 0) else { return }
        let marks: [(String, AnnotationTool, AnnotationColor)] = [
            ("Curvilinear structure segmentation is essential", .highlight, .yellow),
            ("prompt-free", .highlight, .green),
            ("few-shot training", .underline, .red),
            ("cross-domain generalization", .highlight, .blue),
        ]
        for (phrase, tool, color) in marks {
            guard let selected = SelectedText(document.findString(phrase, withOptions: .caseInsensitive).first), let type = tool.markupType else { continue }
            state.colors[tool] = color.rawValue
            editor.addMarkup(type, for: selected)
        }
        let box = page.bounds(for: .cropBox)
        state.colors[.note] = AnnotationColor.yellow.rawValue
        editor.place(.note, at: NSPoint(x: box.midX + 4, y: box.midY + 96), on: page)
        editor.previewType(String(localized: "和 SAM-Med2D 的适配器对比一下"))
        editor.finishCard()
        state.colors[.text] = AnnotationColor.red.rawValue
        editor.place(.text, at: NSPoint(x: box.minX + 52, y: box.maxY - 78), on: page)
        editor.previewType(String(localized: "重点：无需提示的曲线结构分割"))
        editor.finishTextBox()
        if open == "ink" || open.hasPrefix("erase") {
            let start = NSPoint(x: box.midX - 20, y: box.midY + 120)
            editor.addInk(points: (0...40).map { NSPoint(x: start.x + CGFloat($0) * 3, y: start.y + 8 * sin(CGFloat($0) / 4)) }, on: page)
        }
        pdfView.go(to: page)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
            if open == "noteshrink" || open == "notegrow" {
                state.colors[.note] = AnnotationColor.blue.rawValue
                editor.place(.note, at: NSPoint(x: box.maxX - 46, y: box.midY + 40), on: page)
                editor.previewType(String(localized: "Adapter-E 插在 Transformer 块之间，回头看实现细节。\n第二行：对比 SAM-Med2D。\n第三行：消融实验在表 3。\n第四行：代码在 GitHub。"))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                    // Smaller, then (notegrow) larger again, in small steps as a hand drags.
                    editor.previewDragCard(by: NSSize(width: -60, height: 60), steps: 12)
                    if open == "notegrow" { editor.previewDragCard(by: NSSize(width: 160, height: -220), steps: 20) }
                }
            } else if open == "notecorners" || open == "notedelete" {
                let place = NSPoint(x: box.midX, y: box.midY + 40)
                state.colors[.note] = AnnotationColor.blue.rawValue
                editor.place(.note, at: place, on: page)
                if open == "notecorners" { editor.previewType(String(localized: "Adapter-E 插在 Transformer 块之间，回头看实现细节。")) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                    if open == "notedelete" {
                        if let note = page.annotations.last(where: { $0.type == "Text" }) { editor.remove(note) }
                    } else {
                        // As small as it gets, from its upper left corner.
                        editor.previewDragCard(by: NSSize(width: 160, height: -120), steps: 20, from: .topLeft)
                    }
                }
            } else if open == "note" {
                state.colors[.note] = AnnotationColor.blue.rawValue
                editor.place(.note, at: NSPoint(x: box.maxX - 46, y: box.midY + 40), on: page)
                editor.previewType(String(localized: "Adapter-E 插在 Transformer 块之间，回头看实现细节。"))
            } else if open.hasPrefix("erase") {
                // Scribbled over with the small eraser, back and forth along the stroke, as one does: what is left,
                // on the page, in the list and in the saved file.
                let start = NSPoint(x: box.midX - 20, y: box.midY + 120)
                state.eraserSize = .small
                state.tool = .eraser
                // "erasehalf": only the middle of the stroke, so a cut stroke is saved.
                let steps = open == "erasehalf" ? 80 : 240
                let first = open == "erasehalf" ? 80 : 0
                let track = (first...(first + steps)).map { k -> NSPoint in
                    let x = start.x - 6 + CGFloat(k) * 0.55
                    return NSPoint(x: x, y: start.y + 8 * sin((x - start.x) / 12) + (k % 2 == 0 ? 5 : -5))
                }
                pdfView.beginErasing(at: track[0], on: page)
                for point in track.dropFirst() { pdfView.continueErasing(to: point, on: page) }
                pdfView.endErasing()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                    let inks = page.annotations.filter { $0.type == "Ink" }
                    var lines = ["inks on page: \(inks.count) \(inks.map { "\(type(of: $0)) paths=\(($0.paths ?? []).map { "\($0.elementCount)@\($0.bounds)" })" })"]
                    lines.append("rows: \(state.annotations.map(\.kind))")
                    _ = save()
                    let saved = PDFDocument(url: fileURL)?.page(at: 0)?.annotations.map { $0.type ?? "?" } ?? []
                    lines.append("saved: \(saved)")
                    if let log = UserDefaults.standard.string(forKey: "FolioPreviewSnapshotLog") {
                        try? lines.joined(separator: "\n").write(toFile: log, atomically: true, encoding: .utf8)
                    }
                }
            } else if open == "text" {
                state.colors[.text] = AnnotationColor.blue.rawValue
                editor.place(.text, at: NSPoint(x: box.minX + 40, y: box.midY + 120), on: page)
                editor.previewType(String(localized: "这里的结论值得引用"))
            }
        }
    }

    /// Preview hook (-FolioPreviewMenuRender <dir>): the rows of the tools' menus, drawn to <dir>/<tool>-<n>.png.
    func previewRenderMenus(into directory: String) {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let look = NSAppearance(named: appearance)!
            let suffix = appearance == .aqua ? "light" : "dark"
            // Each tool's menu as it opens: its headers and rows, every row as wide as the menu.
            for tool in [AnnotationTool.highlight, .strikeOut, .ink, .rectangle, .text, .eraser] {
                guard let menu = toolMenu(for: tool) else { continue }
                let headerFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
                let width = menu.items.map { item in
                    item.view?.frame.width ?? (item.title as NSString).size(withAttributes: [.font: headerFont]).width + 28
                }.max() ?? 150
                let heights = menu.items.map { $0.isSeparatorItem ? 11 : ($0.view?.frame.height ?? 22) }
                let size = NSSize(width: width, height: heights.reduce(0, +) + 10)
                let image = NSImage(size: size, flipped: true) { _ in
                    look.performAsCurrentDrawingAppearance {
                        (appearance == .aqua ? NSColor(white: 0.97, alpha: 1) : NSColor(white: 0.17, alpha: 1)).setFill()
                        NSRect(origin: .zero, size: size).fill()
                        var y: CGFloat = 5
                        for (item, height) in zip(menu.items, heights) {
                            if item.isSeparatorItem {
                                NSColor.separatorColor.setFill()
                                NSRect(x: 14, y: y + 5, width: width - 28, height: 1).fill()
                            } else if let view = item.view {
                                view.appearance = look
                                view.setFrameSize(NSSize(width: width, height: view.frame.height))
                                if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                                    view.cacheDisplay(in: view.bounds, to: rep)
                                    rep.draw(in: NSRect(x: 0, y: y, width: width, height: height), from: .zero, operation: .sourceOver,
                                             fraction: 1, respectFlipped: true, hints: nil)
                                }
                            } else {
                                (item.title as NSString).draw(at: NSPoint(x: 14, y: y + 4), withAttributes: [.font: headerFont, .foregroundColor: NSColor.secondaryLabelColor])
                            }
                            y += height
                        }
                    }
                    return true
                }
                Self.writePNG(image, scale: 2, to: "\(directory)/menu-\(tool.key)-\(suffix).png")
            }
            // The toolbar's tools, as the toolbar draws them.
            let tools = AnnotationTool.allCases
            let strip = NSImage(size: NSSize(width: CGFloat(tools.count) * 34 + 8, height: 34), flipped: false) { rect in
                look.performAsCurrentDrawingAppearance {
                    (appearance == .aqua ? NSColor(white: 0.95, alpha: 1) : NSColor(white: 0.2, alpha: 1)).setFill()
                    rect.fill()
                    for (index, tool) in tools.enumerated() {
                        let image = AnnotationToolImage.make(tool, color: tool.showsColorOnToolbar ? self.state.color(for: tool).nsColor : nil)
                        image.draw(in: NSRect(x: 8 + CGFloat(index) * 34 + (30 - image.size.width) / 2, y: (34 - image.size.height) / 2,
                                              width: image.size.width, height: image.size.height))
                    }
                }
                return true
            }
            Self.writePNG(strip, scale: 3, to: "\(directory)/toolbar-\(suffix).png")
        }
    }

    /// Preview hook (-FolioPreviewLayerDump <path>): zooms in on the first note, then writes the PDF view's layer tree
    /// (class, size, contents scale) to <path>.txt and the layers as they are rendered to <path>.png.
    func previewLayerDump(path: String) {
        guard let page = pdfView.document?.page(at: 0),
              let note = page.annotations.first(where: { $0 is NoteAnnotation }) ?? page.annotations.first(where: { $0 is InkAnnotation })
        else { try? "no note".write(toFile: path + ".txt", atomically: true, encoding: .utf8); return }
        pdfView.autoScales = false
        pdfView.scaleFactor = note is InkAnnotation ? 1.5 : 4
        pdfView.go(to: note.bounds.insetBy(dx: -40, dy: -40), on: page)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
            var lines: [String] = []
            func walk(_ layer: CALayer, _ depth: Int) {
                guard depth < 14, lines.count < 400 else { return }
                let t = layer.affineTransform()
                lines.append(String(repeating: "  ", count: depth) + "\(type(of: layer)) \(layer.name ?? "") bounds=\(Int(layer.bounds.width))x\(Int(layer.bounds.height)) scale=\(layer.contentsScale) t=\(String(format: "%.2f", t.a)) contents=\(Self.describeContents(of: layer)) delegate=\(layer.delegate.map { String(describing: type(of: $0)) } ?? "-")")
                for sub in layer.sublayers ?? [] { walk(sub, depth + 1) }
            }
            if let layer = pdfView.layer { walk(layer, 0) }
            func views(_ view: NSView, _ depth: Int) {
                lines.append("VIEW " + String(repeating: "  ", count: depth) + "\(type(of: view)) \(Int(view.frame.width))x\(Int(view.frame.height)) bounds=\(Int(view.bounds.width))x\(Int(view.bounds.height))")
                for sub in view.subviews where depth < 10 { views(sub, depth + 1) }
            }
            views(pdfView, 0)
            for index in 0..<min(pdfView.document?.pageCount ?? 0, 4) {
                for annotation in pdfView.document?.page(at: index)?.annotations ?? [] where annotation.type == "Ink" {
                    lines.append("INK page \(index) \(type(of: annotation)) bounds=\(annotation.bounds) width=\(annotation.border?.lineWidth ?? -1) color=\(annotation.color) paths=\((annotation.paths ?? []).map { "\($0.elementCount)@\($0.bounds)" })")
                }
            }
            try? lines.joined(separator: "\n").write(toFile: path + ".txt", atomically: true, encoding: .utf8)
            // The reader's own pictures, each at its own resolution.
            func pictures(_ layer: CALayer) -> [AnnotationPictureLayer] { ((layer as? AnnotationPictureLayer).map { [$0] } ?? []) + (layer.sublayers ?? []).flatMap(pictures) }
            for picture in pdfView.layer.map(pictures) ?? [] { lines.append("PICTURE frame=\(picture.frame) superlayer=\(picture.superlayer?.bounds ?? .zero) flipped=\(picture.superlayer?.isGeometryFlipped ?? false)") }
            for annotation in page.annotations { lines.append("ANNOTATION \(annotation.type ?? "") bounds=\(annotation.bounds)") }
            lines.append("PAGE media=\(page.bounds(for: .mediaBox)) crop=\(page.bounds(for: .cropBox))")
            try? lines.joined(separator: "\n").write(toFile: path + ".txt", atomically: true, encoding: .utf8)
            for (index, picture) in (pdfView.layer.map(pictures) ?? []).enumerated() {
                let scale = picture.contentsScale
                guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(picture.bounds.width * scale), pixelsHigh: Int(picture.bounds.height * scale),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                      let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { continue }
                context.setFillColor(.white)
                context.fill(CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
                context.scaleBy(x: scale, y: scale)
                picture.render(in: context)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + "-picture\(index).png"))
            }
            if let layer = pdfView.layer, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(layer.bounds.width * 2), pixelsHigh: Int(layer.bounds.height * 2),
                                                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
               let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext {
                context.scaleBy(x: 2, y: 2)
                layer.render(in: context)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".png"))
            }
        }
    }

    /// Selects `text` and shows 划词翻译 for it.
    func previewSelectionTranslation(_ text: String, badgeOnly: Bool) {
        // "start…end": from the first phrase to the end of the second (a sentence across lines).
        let ends = text.components(separatedBy: "…")
        guard let document = pdfView.document, let first = document.findString(ends[0], withOptions: .caseInsensitive).first else { return }
        var selection: PDFSelection = first
        if ends.count == 2, let last = document.findString(ends[1], fromSelection: first, withOptions: .caseInsensitive),
           let page = first.pages.first, last.pages.first == page {
            let start = first.range(at: 0, on: page).location
            selection = page.selection(for: NSRange(location: start, length: NSMaxRange(last.range(at: 0, on: page)) - start)) ?? first
        }
        pdfView.select(selection)
        // Text above it, and room below for the popover.
        if let page = selection.pages.first { scrollForPreview(to: selection.bounds(for: page), on: page) }
        // Once the page has scrolled there, so the popover points at the selection.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
            if badgeOnly { selectionTranslation.selectionFinished() } else { selectionTranslation.translateCurrentSelection() }
        }
    }

    // For ScrollSelfTest.
    var fileURLForTest: URL { fileURL }
    func showParallelForTest(_ url: URL) { content.showParallel(url) }
    func closeParallelForTest() { content.showParallel(nil) }
    func replaceParallelForTest(_ url: URL) { content.replaceParallel(with: url) }

    /// `-FolioPreviewReaderInspector closed | <width>`: the right panel beside the pages closed, or open that wide.
    func setInspectorForPreview(_ value: String) {
        if value == "closed" { return split.setInspectorOpen(false) }
        guard let width = Double(value) else { return }
        if !split.isInspectorOpen { split.setInspectorOpen(true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            split.panes.place(split.splitView.bounds.width - width, ofDividerAt: split.splitViewItems.count - 2)
        }
    }

    // For ReaderPanelSelfTest.
    var panelIsOpen: Bool { split.isInspectorOpen }
    /// The page and the height on it under the toolbar, in each PDF view.
    var readingPlaceForTest: [(page: Int, y: Int)] {
        [pdfView, content.parallelView].compactMap { $0 }.compactMap { view in
            guard let place = PageSlide(view)?.place, let index = view.document?.index(for: place.page) else { return nil }
            return (index, Int(place.y))
        }
    }
    func scrollForTest(_ distance: CGFloat) {
        guard let clip = pdfView.documentView?.enclosingScrollView?.contentView else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + (clip.isFlipped ? distance : -distance)))
        pdfView.documentView?.enclosingScrollView?.reflectScrolledClipView(clip)
    }
    var panelFloats: Bool { split.floatingInspector != nil }
    func setPanelOpen(_ open: Bool) { if split.isInspectorOpen != open { split.toggleInspector(nil) } }
    var panelWidthForTest: Int { Int(notesPane.view.frame.width.rounded()) }
    func setPanelWidthForTest(_ width: CGFloat) {
        split.panes.place(split.splitView.bounds.width - width, ofDividerAt: split.splitViewItems.count - 2)
    }

    /// `-FolioPreviewReaderSidebar hidden`: the reader without its left sidebar.
    func hideSidebarForPreview() {
        if !sidebarItem.isCollapsed { split.setCollapsed(sidebarItem, true) }
    }

    /// Screenshot-free check of 对照阅读: both panes visible and on the same page after paging.
    func logParallelState(to log: String) {
        let views = content.view.subviews.compactMap { $0 as? PDFView }
        var lines = ["panes: \(views.map { Int($0.frame.width) })"]
        pdfView.go(to: pdfView.document!.page(at: 0)!)
        pdfView.goToNextPage(nil)
        let pages = views.map { $0.currentPage.flatMap { $0.document?.index(for: $0) } ?? -1 }
        lines.append("pages after next: \(pages)")
        SimulatedDrop.append(lines.joined(separator: "\n") + "\n", to: log)
    }

    /// The narrowest the right panel gets: asks for its minimum and reports what it became, and how wide the views in
    /// it want to be (`-FolioPreviewPanelMin <log>`).
    func probeMinimum(log: String) {
        var lines: [String] = []
        if let panel = split.floatingInspector, let window {
            panel.setWidth(FloatingInspector.minimumWidth)
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            lines.append("floating: asked \(FloatingInspector.minimumWidth) got \(panel.frame.width)")
        }
        lines.append("pane: \(notesPane.view.frame.width) host fitting \(notesHost.view.fittingSize.width) host min \(notesHost.sizeThatFits(in: CGSize(width: 1, height: 800)).width)")
        func walk(_ view: NSView, _ depth: Int) {
            guard depth < 40 else { return }
            let fitting = view.fittingSize.width
            let intrinsic = view.intrinsicContentSize.width
            if fitting > 200 || intrinsic > 150 { lines.append(String(repeating: " ", count: depth) + "\(type(of: view)) fitting \(fitting) intrinsic \(intrinsic) frame \(view.frame.width)") }
            view.subviews.forEach { walk($0, depth + 1) }
        }
        walk(notesHost.view, 0)
        lines += ChatPanel(controller: chat).debugMinimums()
        try? lines.joined(separator: "\n").write(toFile: log, atomically: true, encoding: .utf8)
    }

    /// `-FolioChatResizeProbe <log>`: the floating panel made wider and narrower step by step, as a drag does, and
    /// how long each step's layout and drawing takes on the main thread.
    func probeResize(log: String) {
        guard let panel = split.floatingInspector, let window else {
            try? "FAIL no floating panel".write(toFile: log, atomically: true, encoding: .utf8)
            return
        }
        let start = panel.frame.width
        var times: [Double] = []
        let count = max(UserDefaults.standard.integer(forKey: "FolioChatResizeSteps"), 120)
        for step in 0..<count {
            let offset = step % 120 < 60 ? step % 120 : 120 - step % 120
            let t0 = CACurrentMediaTime()
            panel.setWidth(start + CGFloat(offset) * 4)
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            times.append((CACurrentMediaTime() - t0) * 1000)
        }
        panel.setWidth(start)
        let sorted = times.sorted()
        let line = String(format: "steps %d  mean %.2f ms  p90 %.2f ms  max %.2f ms", times.count,
                          times.reduce(0, +) / Double(times.count), sorted[Int(Double(sorted.count) * 0.9)], sorted.last ?? 0)
        try? line.write(toFile: log, atomically: true, encoding: .utf8)
    }

    var textEditState: String { textEditMode?.stateDescription ?? "off" }

    /// The edit layer, for the self-test.
    var selfTestEditLayer: PDFTextEditMode? { textEditMode }

    var offersMarkAsRead: Bool { content.readOffer.isShown }

    /// Where 标为已读 is in the window (its button is the part of the capsule between the words and the close mark).
    func readOfferButtonPoint() -> NSPoint? { content.readOfferPoint() }

    private static func writePNG(_ image: NSImage, scale: CGFloat, to path: String) {
        let width = Int(image.size.width * scale), height = Int(image.size.height * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// Preview hook: what a layer holds (an image: its size and how many of its pixels show).
    nonisolated private static func describeContents(of layer: CALayer) -> String {
        guard let contents = layer.contents else { return "none" }
        guard CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else {
            // A backing store: rendered, how many of its pixels show.
            let width = max(Int(layer.bounds.width), 1), height = max(Int(layer.bounds.height), 1)
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return "store" }
            layer.render(in: context)
            guard let data = context.data else { return "store" }
            let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
            var shown = 0
            for index in 0..<(width * height) where bytes[index * 4 + 3] != 0 { shown += 1 }
            return "store shown=\(shown)/\(width * height)"
        }
        let image = contents as! CGImage
        guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return "image \(image.width)x\(image.height)" }
        var shown = 0
        let length = CFDataGetLength(data), step = max(image.bitsPerPixel / 8, 1)
        var index = 0
        while index + step <= length { if bytes[index + (image.alphaInfo == .premultipliedFirst || image.alphaInfo == .first ? 0 : step - 1)] != 0 { shown += 1 }; index += step }
        return "image \(image.width)x\(image.height) shown=\(shown)"
    }

    /// Scrolls so the top of `rect` (page space) is a third of the way down the view (`go(to:)` only scrolls as little
    /// as it must, which can leave it at the bottom edge).
    func scrollForPreview(to rect: NSRect, on page: PDFPage) {
        guard let clip = pdfView.documentView?.enclosingScrollView?.contentView else { return }
        let top = clip.convert(pdfView.convert(NSPoint(x: rect.minX, y: rect.maxY), from: page), from: pdfView)
        var visible = clip.bounds
        visible.origin.y = clip.isFlipped ? top.y - visible.height / 3 : top.y - visible.height * 2 / 3
        clip.scroll(to: clip.constrainBoundsRect(visible).origin)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
    }
}
#endif
