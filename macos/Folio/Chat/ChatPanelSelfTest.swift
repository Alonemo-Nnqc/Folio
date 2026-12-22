#if DEBUG
import AppKit
import FolioAgent
import FolioChat
import FolioCore
import FolioTranslate

/// `-FolioChatPanelSelfTest <log>` (with `-FolioPreviewOpenReader <title>`): the chat's message box, stopping an answer,
/// and how one is shown while it is written. The agent is a stand-in for Claude Code that answers with
/// `-FolioChatAnswer <file>`: no account is used.
enum ChatPanelSelfTest {
    static func run(model: AppModel, fileId: String, log: String) {
        Task { @MainActor in
            var lines: [String] = []
            func check(_ ok: Bool, _ what: String) {
                lines.append((ok ? "ok   " : "FAIL ") + what)
                try? (lines.joined(separator: "\n") + "\n").write(toFile: log, atomically: true, encoding: .utf8)
            }
            func wait(_ seconds: Double = 5, until condition: () -> Bool) async -> Bool {
                let deadline = Date().addingTimeInterval(seconds)
                while Date() < deadline, !condition() { try? await Task.sleep(for: .milliseconds(50)) }
                return condition()
            }
            @MainActor func page(_ script: String) async -> String {
                await withCheckedContinuation { done in
                    guard let web = ChatTranscriptView.Coordinator.latest?.webView else { return done.resume(returning: "no page") }
                    web.evaluateJavaScript(script) { value, error in done.resume(returning: value.map { "\($0)" } ?? "\(error?.localizedDescription ?? "nil")") }
                }
            }
            try? await Task.sleep(for: .seconds(1.5))
            let folder = FileManager.default.temporaryDirectory.appending(path: "folio-stand-in-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: folder) }
            let command = folder.appending(path: "claude"), slow = folder.appending(path: "slow")
            let answer = UserDefaults.standard.string(forKey: "FolioChatAnswer").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? "一。\n\n二 **重** 三。\n\n- [ ] 四\n- [x] 五\n"
            /// What the stand-in answers with from now on: deltas of a few characters, then the turn's end, or nothing until
            /// it is interrupted.
            func answering(_ text: String, ends: Bool) throws {
                func event(_ value: JSONValue) -> String { JSONValue.object(["type": "stream_event", "session_id": "s", "event": value]).encoded() }
                var script = [event(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]])]
                var rest = Substring(text)
                while !rest.isEmpty {
                    script.append(event(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": .string(String(rest.prefix(12)))]]))
                    rest = rest.dropFirst(12)
                }
                if ends {
                    let usage: JSONValue = ["input_tokens": 4000, "cache_read_input_tokens": 80000, "output_tokens": 400]
                    script.append(JSONValue.object(["type": "assistant", "session_id": "s", "message": ["model": "stand-in", "usage": usage, "content": []]]).encoded())
                    script.append(JSONValue.object(["type": "result", "subtype": "success", "is_error": false, "session_id": "s", "usage": usage,
                                                    "modelUsage": ["stand-in": ["contextWindow": 200000]]]).encoded())
                }
                try (script.joined(separator: "\n") + "\n").write(to: folder.appending(path: "answer"), atomically: true, encoding: .utf8)
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data().write(to: slow)
                try answering(answer, ends: false)
                try #"""
                #!/bin/sh
                here=$(dirname "$0")
                [ -f "$here/slow" ] && sleep 20
                while IFS= read -r line; do
                  case "$line" in
                    *control_request*) id=$(printf '%s' "$line" | sed 's/.*"request_id":"\([^"]*\)".*/\1/')
                      printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":{}}}\n' "$id"
                      case "$line" in *interrupt*) echo '{"type":"result","subtype":"error_during_execution","is_error":true,"result":"interrupted","session_id":"s"}';; esac;;
                    *'"type":"user"'*) echo '{"type":"system","subtype":"init","session_id":"s"}'
                      while IFS= read -r part; do printf '%s\n' "$part"; sleep 0.02; done < "$here/answer";;
                  esac
                done
                """#.write(to: command, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
            } catch { return check(false, "stand-in: \(error)") }
            model.settings.translationFields[LocalAgent.claude.serviceID, default: [:]]["stand-in-path"] = command.path

            guard let reader = model.readers.reader(for: fileId), let controller = reader.chat else { return check(false, "reader opens") }
            reader.focusChat(nil)
            controller.newChat()
            controller.choose(agent: .claude)
            func find(_ view: NSView?) -> ComposerTextView? { view.flatMap { ($0 as? ComposerTextView) ?? $0.subviews.lazy.compactMap(find).first } }
            guard await wait(until: { controller.session?.agent == .claude && find(reader.window?.contentView) != nil }),
                  let session = controller.session, let box = find(reader.window?.contentView) else { return check(false, "chat opens") }
            /// Lets the event end, as after a key: the undo manager keeps what one event did as one step.
            @MainActor func endEvent() async {
                if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                  context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(event, atStart: false) }
                try? await Task.sleep(for: .milliseconds(250))
            }
            @MainActor func type(_ text: String) async {
                box.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
                await endEvent()
            }
            @MainActor func clear() async {
                controller.draft = ""
                _ = await wait { box.string.isEmpty }
                await endEvent()
            }
            @MainActor func escape() async {
                box.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                try? await Task.sleep(for: .milliseconds(250))
            }

            // The message box.
            await type("比较 @")
            await escape()
            check(controller.draft == "比较 @", "Esc closes the list and leaves the draft: \(controller.draft)")
            await clear()
            await type("它的方法")
            controller.handle(["type": "askAbout", "text": "BLEU"])
            check(controller.draft.hasPrefix("它的方法\n") && controller.draft.contains("BLEU"), "asking about an answer's words keeps the draft: \(controller.draft)")
            await clear()

            // Stopped before the agent is up.
            await type("第一个问题")
            controller.send()
            check(await wait { session.isConnecting }, "the agent is starting")
            let asked = Date()
            controller.stop()
            check(await wait { !session.isRunning && !session.isConnecting }, "stops while the agent starts, after \(String(format: "%.1f", Date().timeIntervalSince(asked))) s")
            check(session.messages.last?.blocks == [.stopped], "says it was stopped")
            check(await wait { box.string.isEmpty }, "the box is empty after sending")
            await endEvent()
            box.undoManager?.undo()
            check(await wait { controller.draft == "第一个问题" }, "⌘Z brings the question back: \(controller.draft)")
            await clear()

            // An answer while it is written: what stands there is not made again, so words can be selected in it.
            try? FileManager.default.removeItem(at: slow)
            await type("第二个问题")
            controller.send()
            check(await wait(20) { (session.messages.last?.plainText.count ?? 0) > min(60, answer.count / 2) }, "the answer comes in")
            let first = "[...document.querySelectorAll('article')].at(-1)?.querySelector('.text > *')"
            for _ in 0..<60 where await page("!!\(first)") != "1" { try? await Task.sleep(for: .milliseconds(100)) }
            _ = await page("window.kept = \(first); (() => { const node = document.createTreeWalker(window.kept, 4).nextNode(); getSelection().setBaseAndExtent(node, 0, node, Math.min(6, node.length)); })(); window.words = String(getSelection()); 1")
            let selectedAt = session.messages.last?.plainText.count ?? 0
            check(selectedAt < answer.count / 2, "words selected while it is written (\(selectedAt) of \(answer.count))")
            check(await wait(60) { session.messages.last?.plainText.count ?? 0 >= answer.trimmingCharacters(in: .whitespacesAndNewlines).count }, "the whole answer is in")
            try? await Task.sleep(for: .seconds(1.5))
            check(await page("window.kept === \(first)") == "1", "its first paragraph is the same element")
            check(await page("window.words.length > 0 && String(getSelection()) === window.words") == "1", "words selected in it stay selected")
            // The transcript scrolls by itself while an answer is written: 追问 goes with the words, not away.
            for (top, shown) in [("0", true), ("1e9", false), ("0", true)] {
                _ = await page("document.querySelector('.scroller').scrollTop = \(top); 1")
                try? await Task.sleep(for: .milliseconds(300))
                check(await page("document.querySelector('.ask-about').hidden") == (shown ? "0" : "1"), "追问 \(shown ? "is over the words in view" : "goes when they are out of view")")
            }
            // Asked meanwhile: it waits, in a line over the box; back into the box to be changed.
            @MainActor func enter() async {
                box.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                try? await Task.sleep(for: .milliseconds(250))
            }
            let before = session.messages.count
            await type("排着的问题")
            await enter()
            check(session.queue.map(\.text) == ["排着的问题"] && session.messages.count == before && controller.draft.isEmpty, "a question asked meanwhile waits")
            await type("还有一个")
            // `-FolioChatLeave queue`: left as it is here, for a screenshot.
            if UserDefaults.standard.string(forKey: "FolioChatLeave") == "queue" {
                await enter()
                await type("第三个问题")
                return check(true, "left with messages waiting")
            }
            controller.editQueued(session.queue[0].id)
            check(session.queue.isEmpty && controller.draft == "还有一个\n排着的问题", "it can be changed: \(controller.draft)")
            await clear()
            controller.stop()
            check(await wait { !session.isRunning }, "stops")
            check(session.messages.last?.blocks.last == .stopped && session.messages.last?.plainText.isEmpty == false, "what was written stays, and says it was stopped")
            try? await Task.sleep(for: .seconds(1.5))
            _ = await page("getSelection().removeAllRanges(); 1")
            check(await page("document.querySelectorAll('article .ended').length") == "2", "shown under both answers")
            check(await page("document.querySelectorAll('article .link').length") == "1", "only the last question can be asked again")
            check(await page("document.querySelectorAll('article:last-of-type .task').length") == "\(answer.components(separatedBy: "\n- [").count - 1)", "tasks have their boxes")
            check(await page("document.querySelectorAll('.katex-error').length") == "0", "no formula in red")
            // `-FolioChatScroll <0…1>`: where the transcript is left, for a screenshot.
            if let at = UserDefaults.standard.string(forKey: "FolioChatScroll") {
                _ = await page("(() => { const s = document.querySelector('.scroller'); s.scrollTop = \(at) * s.scrollHeight; return 1 })()")
            }
            if UserDefaults.standard.string(forKey: "FolioChatScroll") == nil {
                // One that waits, sent at once: what is being written stops for it.
                let count = session.messages.count
                await type("第三个问题")
                await enter()
                check(await wait(10) { session.messages.last?.hasWords == true }, "another answer comes in")
                try? await Task.sleep(for: .milliseconds(400))
                let atEnd = "(() => { const s = document.querySelector('.scroller'); return s.scrollHeight - s.scrollTop - s.clientHeight < 48 })()"
                check(await page(atEnd) == "1", "the transcript goes to what was asked")
                await type("第四个问题")
                await enter()
                let short = "好的：\n\n```python\nloss.backward()\n```\n"
                try? answering(short, ends: true)
                if let waiting = session.queue.first { controller.sendNow(waiting.id) }
                check(await wait(10) { !session.isRunning && session.messages.count == count + 4 }, "a waiting question goes at once")
                check(session.messages.last?.plainText.contains("loss.backward()") == true && session.messages[count + 1].blocks.last == .stopped, "the answer before it stopped")
                check(session.contextUsage.map { $0.used == 84400 && $0.size == 200000 } == true, "how full the context is")
                try? await Task.sleep(for: .seconds(1))
                check(await page("document.querySelectorAll('article:last-of-type [data-copy-code]').length") == "1", "the code has its button")
                // Nothing came: said, and asked again in place.
                try? answering("", ends: true)
                await type("第五个问题")
                await enter()
                check(await wait(10) { !session.isRunning && session.messages.count == count + 6 }, "a turn without a word ends")
                try? await Task.sleep(for: .milliseconds(500))
                check(await page("document.querySelector('article:last-of-type .ended')?.innerText") == "智能体没有给出回答\n重试", "says that nothing came")
                try? answering(short, ends: true)
                _ = await page("document.querySelector('article:last-of-type .link').click(); 1")
                check(await wait(10) { !session.isRunning && session.messages.last?.hasWords == true }, "asked again")
                check(session.messages.count == count + 6 && session.messages.filter { $0.plainText == "第五个问题" }.count == 1, "the question is not repeated")
                try? await Task.sleep(for: .seconds(1))
                check(await page("\(atEnd) && document.querySelector('.jump').hidden") == "1", "still at the end, with nothing new to go to")
                // A paper for a "@" in the middle of what is written.
                await type("比较  和这篇")
                box.setSelectedRange(NSRange(location: 3, length: 0))
                await type("@")
                let papers = session.context.count
                await enter()
                check(controller.draft == "比较  和这篇" && session.context.count == papers + 1 && box.selectedRange().location == 3,
                      "a paper is added at a “@” in the middle: \(controller.draft) \(box.selectedRange())")
                await clear()
                if UserDefaults.standard.string(forKey: "FolioChatLeave") != "answers" { await type("看看 @") }
            }
            lines.append("DONE \(lines.filter { $0.hasPrefix("FAIL") }.count) failed")
            check(true, "end")
        }
    }
}
#endif
