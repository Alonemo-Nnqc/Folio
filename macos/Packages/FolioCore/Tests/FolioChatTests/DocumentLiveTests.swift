import AppKit
import Foundation
import Testing
@testable import FolioTranslate
@testable import FolioChat
@testable import FolioCore

/// Papers go to the agent as their PDFs (CHAT-22), with a real agent and its own login:
/// `FOLIO_LIVE_DOCUMENTS=antigravity swift test --filter DocumentLive` (`FOLIO_LIVE_PDF=<path>` asks about that one too).
@Suite struct DocumentLiveTests {
    /// A page whose only content is a picture: nothing of it is in the PDF's text.
    private static func picturePDF(_ number: String, _ color: NSColor) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "folio-picture-\(UUID().uuidString).pdf")
        var box = CGRect(x: 0, y: 0, width: 600, height: 400)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        let image = NSImage(size: box.size, flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            color.setFill(); NSBezierPath(ovalIn: NSRect(x: 60, y: 120, width: 160, height: 160)).fill()
            (number as NSString).draw(at: NSPoint(x: 280, y: 160), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 80), .foregroundColor: NSColor.black])
            return true
        }
        context.beginPDFPage(nil)
        context.draw(try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil)), in: box)
        context.endPDFPage()
        context.closePDF()
        return url
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["FOLIO_LIVE_DOCUMENTS"] != nil)) func theAgentSeesThePaper() async throws {
        let environment = ProcessInfo.processInfo.environment
        let agent = try #require(LocalAgent(rawValue: environment["FOLIO_LIVE_DOCUMENTS"] ?? ""))
        let library = try Library.temporary()
        func add(_ title: String, _ pdf: URL) throws -> ChatContextItem {
            guard case .created(let id) = try library.createItem(Metadata(title: title)) else { throw CocoaError(.fileWriteUnknown) }
            _ = try library.addFiles([pdf], toItem: id, autoRename: false)
            return ChatContextItem(kind: .item, ref: id, label: title)
        }
        let chats = FileManager.default.temporaryDirectory.appending(path: "folio-chats-\(UUID().uuidString)", directoryHint: .isDirectory)
        let chat = ChatEnvironment(chatsFolder: chats, access: .full)
        let first = try add("Green study", try Self.picturePDF("4719", .systemGreen))
        let session = ChatSession(library: library, environment: chat, agent: agent, model: nil, effort: nil, context: [first])
        func ask(_ session: ChatSession, _ text: String) async -> String {
            await session.send(text)
            let answer = session.messages.last
            print("Q:", text, "\nA:", answer?.plainText ?? "-", "\ntools:", answer?.blocks.compactMap { if case .tool(let call) = $0 { call.title } else { nil } } ?? [])
            return answer?.plainText.lowercased() ?? ""
        }
        let one = await ask(session, "Which number is in the picture of the paper, and what colour is the circle? One short line.")
        #expect(one.contains("4719") && one.contains("green"))

        // Added while the agent runs.
        session.addContext([try add("Red study", try Self.picturePDF("8053", .systemRed))])
        let two = await ask(session, "And the same for the paper I just added (P2)? One short line.")
        #expect(two.contains("8053") && two.contains("red"))
        let given = session.workspace.given(to: session.conversation.sessionId)
        #expect(given.count == 2)
        await session.close()

        // Continued later: the session has both, they are not sent again.
        let again = try ChatSession(library: library, environment: chat, conversation: session.conversation)
        let three = await ask(again, "Both numbers again, smaller first, without opening anything.")
        #expect(three.contains("4719") && three.contains("8053"))
        await again.close()

        if let path = environment["FOLIO_LIVE_PDF"] {
            for path in path.split(separator: ":") {
                let item = try add("A paper", URL(filePath: String(path)))
                let large = ChatSession(library: library, environment: chat, agent: agent, model: nil, effort: nil, context: [item])
                let answer = await ask(large, "In one line: the paper's title and what its Figure 1 shows.")
                #expect(answer.count > 20)
                print("attached:", large.workspace.given(to: large.conversation.sessionId).count)
                await large.close()
            }
        }
        try? FileManager.default.removeItem(at: chats)
    }
}
