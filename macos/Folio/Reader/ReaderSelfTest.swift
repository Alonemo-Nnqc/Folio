import AppKit
import FolioCore
import PDFKit

/// `-FolioReaderSelfTest <log>` (with `-FolioPreviewOpenReader <title>`): drives the open reader through
/// the same editor, save and position code the mouse uses, then checks the file on disk. No input events.
enum ReaderSelfTest {
    static func run(model: AppModel, fileId: String, log: String) {
        Task { @MainActor in
            var lines: [String] = []
            func note(_ line: String) { lines.append(line) }
            func check(_ ok: Bool, _ what: String) { note((ok ? "PASS " : "FAIL ") + what) }
            try? await Task.sleep(for: .seconds(1.5))
            guard let reader = model.readers.reader(for: fileId), let document = reader.pdfView.document,
                  let editor = reader.pdfView.editor else {
                SimulatedDrop.append("FAIL reader did not open\n", to: log)
                return
            }
            let url = model.fileURL(model.snapshot.files[fileId]!)
            let oldHash = model.snapshot.files[fileId]?.sha256
            check(reader.window?.tabGroup?.selectedWindow === reader.window, "reader tab is selected")
            check(reader.window?.tabGroup?.windows.contains(model.libraryWindow!) == true, "reader shares the library's tab group")
            check(document.page(at: 0) is ReaderPage, "pages are ReaderPage")

            // Markup from the first text line of page 1. (PDFKit adds a Popup next to every note,
            // so counts ignore popups.)
            let page = document.page(at: 0)!
            func count() -> Int { page.annotations.filter { $0.type != "Popup" }.count }
            let textLines = page.selection(for: page.bounds(for: .mediaBox))?.selectionsByLine() ?? []
            let line = textLines.first { ($0.string ?? "").trimmingCharacters(in: .whitespaces).count > 10 }
            check(line != nil, "page 1 has a text line")
            let before = count()
            let annotationsMenu = ReaderMenus.menus().last?.1
            let exportAction = #selector(ReaderWindowController.exportHighlights(_:))
            check(annotationsMenu?.items.last?.action == exportAction, "export is the last item in Annotations")
            if before == 0, let export = annotationsMenu?.items.last {
                check(!reader.validateMenuItem(export), "export is disabled when there are no highlights")
            }
            // Without real input events nothing closes AppKit's per-event undo groups, so group by hand.
            let undo = reader.window?.undoManager
            undo?.groupsByEvent = false
            func step(_ body: () -> Void) { undo?.beginUndoGrouping(); body(); undo?.endUndoGrouping() }
            if let line, let index = textLines.firstIndex(where: { $0 === line }), index + 1 < textLines.count {
                let first = line.range(at: 0, on: page)
                let second = textLines[index + 1].range(at: 0, on: page)
                if first.length > 6, second.length > 6 {
                    let start = NSMaxRange(first) - 6
                    let end = second.location + 6
                    if end > start, let selection = page.selection(for: NSRange(location: start, length: end - start)),
                       let text = selection.string {
                        var highlight: PDFAnnotation?
                        step { highlight = editor.addMarkup(.highlight, for: selection).first }
                        let row = highlight.flatMap { annotation in
                            reader.state.annotations.first { $0.id == ObjectIdentifier(annotation) }
                        }
                        check(row?.text == AnnotationEditor.clean(text), "sidebar shows only the marked parts of two lines")
                        if highlight != nil { undo?.undo() }
                    }
                }
            }
            if let window = reader.window, let line {
                let view = reader.pdfView
                reader.state.tool = .select
                window.makeFirstResponder(view)
                for (key, code, subtype) in [("h", UInt16(4), "Highlight"), ("u", UInt16(32), "Underline"),
                                             ("k", UInt16(40), "StrikeOut")] {
                    view.setCurrentSelection(line, animate: false)
                    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                       windowNumber: window.windowNumber, context: nil, characters: key,
                                                       charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else { continue }
                    let previous = page.annotations.filter { $0.type == subtype }.count
                    step { window.sendEvent(event) }
                    check(page.annotations.filter { $0.type == subtype }.count == previous + 1
                          && reader.state.tool == .select && view.currentSelection == nil,
                          "Choose + \(key.uppercased()) applies \(subtype) and keeps Choose active")
                    if count() > before { undo?.undo() }
                    check(count() == before, "undo restores annotations after \(key.uppercased())")
                }
            }
            let range = line?.range(at: 0, on: page)
            let first = range.flatMap { page.selection(for: NSRange(location: $0.location + 4, length: 6)) }
            let second = range.flatMap { page.selection(for: NSRange(location: $0.location, length: 7)) }
            check(first != nil && second != nil, "two overlapping text selections")
            step { if let first { editor.addMarkup(.highlight, for: first) } }
            check(count() == before + 1, "highlight added")
            step { if let second { editor.addMarkup(.highlight, for: second) } }
            let union = first.flatMap { initial in second.map { initial.bounds(for: page).union($0.bounds(for: page)) } }
            check(count() == before + 1 && page.annotations.contains {
                $0.type == "Highlight" && $0.bounds == union
            }, "overlapping highlights merge into one covering both selections")
            undo?.undo()
            check(count() == before + 1 && page.annotations.contains {
                $0.type == "Highlight" && $0.bounds == first?.bounds(for: page)
            }, "undo restores the original highlight")
            undo?.redo()
            check(count() == before + 1 && page.annotations.contains {
                $0.type == "Highlight" && $0.bounds == union
            }, "redo restores the merged highlight")
            // Separate run-loop turns, like separate clicks: one undo step each.
            try? await Task.sleep(for: .milliseconds(100))
            reader.state.colors[.highlight] = AnnotationColor.blue.rawValue
            step { editor.addInk(points: [NSPoint(x: 100, y: 100), NSPoint(x: 140, y: 130), NSPoint(x: 180, y: 110)], on: page) }
            try? await Task.sleep(for: .milliseconds(100))
            let note = PDFAnnotation(bounds: NSRect(x: 300, y: 300, width: 20, height: 20), forType: .text, withProperties: nil)
            note.contents = "Folio 自测便签"
            step { editor.add(note, to: page) }
            check(count() == before + 3, "ink and note added")
            check(reader.state.annotations.count >= 3, "sidebar lists annotations (\(reader.state.annotations.count))")
            if let range, let text = page.selection(for: NSRange(location: range.location, length: 10))?.string,
               let export = annotationsMenu?.items.last {
                let quote = "> \(AnnotationEditor.clean(text))"
                let expected = String(localized: "\(quote)\n> —— 第 \(1) 页")
                let markdown = reader.highlightsMarkdown()
                check(reader.validateMenuItem(export) && markdown?.contains(expected) == true
                      && markdown?.contains("Folio 自测便签") == false,
                      "Markdown export includes live highlight text and page number and excludes the sticky note")
            }
            check(page.annotations.contains { $0 is InkAnnotation }, "ink is drawn by the reader (sharp)")
            check(CrispDrawing.isActive, "the reader draws notes, text boxes and ink itself")
            // A stroke run off the page's edge keeps only what is on the page.
            let box = page.bounds(for: .cropBox)
            let runs = AnnotationEditor.runs(of: [NSPoint(x: box.maxX - 20, y: 200), NSPoint(x: box.maxX + 30, y: 200), NSPoint(x: box.maxX + 30, y: 260), NSPoint(x: box.maxX - 20, y: 260)], inside: box)
            check(runs.count == 2 && runs.flatMap { $0 }.allSatisfy { $0.x <= box.maxX + 0.001 }, "ink off the page's edge is cut at the edge (\(runs))")

            // Undo / redo through the window's undo manager (⌘Z / ⇧⌘Z).
            try? await Task.sleep(for: .milliseconds(100))
            reader.window?.undoManager?.undo()
            check(count() == before + 2, "undo removes the last annotation")
            reader.window?.undoManager?.redo()
            check(count() == before + 3, "redo restores it")
            // 方框 (READER-31), drawn, sized by a handle and moved by its line with the mouse's own events, in the window.
            if let window = reader.window {
                let view = reader.pdfView
                nonisolated(unsafe) let sheet = page
                func inWindow(_ point: NSPoint) -> NSPoint { view.convert(view.convert(point, from: sheet), to: nil) }
                func drag(_ from: NSPoint, _ to: NSPoint) {
                    let points = [from, NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), to].map(inWindow)
                    for (type, point) in [(NSEvent.EventType.leftMouseDown, points[0]), (.leftMouseDragged, points[1]), (.leftMouseDragged, points[2]), (.leftMouseUp, points[2])] {
                        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                        switch type {
                        case .leftMouseDown: view.mouseDown(with: event)
                        case .leftMouseDragged: view.mouseDragged(with: event)
                        default: view.mouseUp(with: event)
                        }
                    }
                }
                func near(_ a: NSRect?, _ b: NSRect) -> Bool {
                    guard let a else { return false }
                    return abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.maxX - b.maxX) < 1 && abs(a.maxY - b.maxY) < 1
                }
                view.go(to: NSRect(x: 100, y: 700, width: 10, height: 10), on: page)
                editor.returnsToSelect = true
                reader.state.tool = .rectangle
                view.tool = .rectangle
                step { drag(NSPoint(x: 120, y: 640), NSPoint(x: 260, y: 560)) }
                let box = page.annotations.last { $0.type == "Square" }
                check(box is RectangleAnnotation && near(box?.bounds, NSRect(x: 120, y: 560, width: 140, height: 80)), "a drag draws a rectangle (\(box?.bounds ?? .zero))")
                check(reader.state.tool == .select && view.selectedAnnotation === box, "then it is selected, with the select tool")
                check(box?.border?.lineWidth == CGFloat(model.settings.rectangleLineWidth), "with the line width chosen")
                step { drag(NSPoint(x: 260, y: 560), NSPoint(x: 300, y: 520)) }
                check(near(box?.bounds, NSRect(x: 120, y: 520, width: 180, height: 120)), "its corner sizes it (\(box?.bounds ?? .zero))")
                undo?.undo()
                check(near(box?.bounds, NSRect(x: 120, y: 560, width: 140, height: 80)), "undo puts its size back")
                undo?.redo()
                step { drag(NSPoint(x: 160, y: 640), NSPoint(x: 170, y: 650)) }
                check(near(box?.bounds, NSRect(x: 130, y: 530, width: 180, height: 120)), "its line moves it (\(box?.bounds ?? .zero))")
                view.selectAnnotation(nil)
                // PDFKit takes this click and waits for the button to come up in the event queue.
                if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: inWindow(NSPoint(x: 201, y: 590)), modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: 1, pressure: 0) { window.postEvent(up, atStart: false) }
                drag(NSPoint(x: 200, y: 590), NSPoint(x: 201, y: 590))
                check(view.selectedAnnotation == nil, "a click inside it is not on it")
                let had = count()
                view.tool = .rectangle
                drag(NSPoint(x: 400, y: 600), NSPoint(x: 402, y: 601))
                check(count() == had, "a click that slipped draws nothing")
                editor.resetTool()
                if let box { step { editor.setContents(box, "Folio 自测方框") } }
            }
            let textBox = TextBoxAnnotation(bounds: NSRect(x: 80, y: 60, width: 160, height: 20), forType: .freeText, withProperties: nil)
            textBox.font = .systemFont(ofSize: 14)
            textBox.contents = "/Folio 自测文本框"
            step { editor.add(textBox, to: page) }
            step { editor.setColor(textBox, .systemRed) }
            func rgb(_ color: NSColor?) -> [Int] {
                guard let color = color?.usingColorSpace(.sRGB) else { return [] }
                return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 20).rounded()) }
            }
            let chosen = rgb(textBox.fontColor)
            undo?.groupsByEvent = true
            check(reader.window?.isDocumentEdited == true, "window shows unsaved changes")

            // Save and read the file back with a fresh PDFKit document (as Preview would).
            check(reader.save(), "save succeeds")
            check(reader.window?.isDocumentEdited == false, "edited dot cleared after save")
            let reopened = PDFDocument(url: url)
            let types = reopened?.page(at: 0)?.annotations.compactMap(\.type) ?? []
            check(types.contains("Highlight") && types.contains("Ink") && types.contains("Text") && types.contains("Square"),
                  "annotations are in the file: \(types)")
            check(reopened?.page(at: 0)?.annotations.contains { $0.contents == "Folio 自测便签" } == true, "note text saved")
            // Every other reader draws an annotation from its picture: one left empty showed nowhere.
            let empty = reopened?.page(at: 0).map { AppearanceRepair.emptyAppearances(on: $0).map(\.subtype) } ?? ["?"]
            check(empty.isEmpty, "notes, text boxes and ink are saved with their pictures (empty: \(empty))")
            let savedText = reopened?.page(at: 0)?.annotations.last { $0.contents == "/Folio 自测文本框" }
            let found = rgb(savedText?.fontColor)
            check(savedText?.font?.pointSize == 14 && found == chosen && found != [0, 0, 0], "the text box keeps its text, size and colour (\(found), \(chosen))")
            let savedBox = reopened?.page(at: 0)?.annotations.last { $0.type == "Square" }
            check(savedBox?.contents == "Folio 自测方框" && abs((savedBox?.bounds.width ?? 0) - 180) < 1, "the rectangle's comment and size are saved")
            check(AnnotationReader.annotations(in: url).contains { $0.kind == .rectangle && $0.comment == "Folio 自测方框" }, "a commented rectangle is listed with the paper's annotations")
            let hidden = (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path))?
                .filter { $0.contains("folio-saving") } ?? []
            check(hidden.isEmpty, "no temporary files left")

            // Reading position: go to page 2, close, reopen.
            let target = min(2, document.pageCount - 1)
            reader.pdfView.go(to: document.page(at: target)!)
            try? await Task.sleep(for: .seconds(0.5))
            reader.window?.performClose(nil)
            try? await Task.sleep(for: .seconds(1))
            check(model.readers.reader(for: fileId) == nil, "tab closed")
            let saved = try? model.library.readingState(fileId: fileId)
            check(saved?.pageIndex == target, "position saved (page \(saved.map { $0.pageIndex + 1 } ?? 0))")
            model.readers.open(fileId: fileId)
            try? await Task.sleep(for: .seconds(1.5))
            let again = model.readers.reader(for: fileId)
            let current = again?.pdfView.currentPage.flatMap { again?.pdfView.document?.index(for: $0) }
            check(current == target, "position restored (page \((current ?? -1) + 1))")
            check(again?.state.annotations.count == reader.state.annotations.count, "annotations reload with the file")
            let reloaded = again?.pdfView.document?.page(at: 0)?.annotations ?? []
            check(reloaded.contains { $0 is InkAnnotation } && reloaded.contains { $0 is NoteAnnotation } && reloaded.contains { $0 is RectangleAnnotation }, "reopened ink, notes and rectangles are the reader's own classes")
            // Ink read from the file is drawn opaque (it was drawn fully transparent: invisible, yet in the list).
            let opacities = reloaded.compactMap { ($0 as? InkAnnotation)?.opacity }
            check(!opacities.isEmpty && opacities.allSatisfy { $0 > 0.99 }, "reopened ink is drawn opaque (\(opacities))")

            // Library follows the file: fingerprint updated, item marked as being read.
            try? await Task.sleep(for: .seconds(1))
            check(model.snapshot.files[fileId]?.sha256 != oldHash, "file fingerprint refreshed")
            check(model.snapshot.items[model.snapshot.files[fileId]!.itemId]?.readStatus != .unread, "item no longer unread")

            // Notes from the reader.
            let itemId = model.snapshot.files[fileId]!.itemId
            model.appendToNote(itemId: itemId, "> quoted text\n> —— 第 1 页")
            check((try? model.library.note(for: itemId))?.contains("quoted text") == true, "添加到笔记 writes the note")
            SimulatedDrop.append(lines.joined(separator: "\n") + "\nDONE\n", to: log)
        }
    }
}
