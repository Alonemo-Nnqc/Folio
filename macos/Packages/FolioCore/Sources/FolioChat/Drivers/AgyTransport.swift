import Foundation
import FolioTranslate

/// A chat's line to the one agy process Folio runs (see AgyServer): to the driver, an agent of its own. Closing or ending it
/// ends the chat's session, never the process, which other chats and translations may be using.
final class AgyTransport: ChatTransport {
    private let client: AgyServer.Client

    init(_ server: AgyServer) { client = server.connect() }

    var lines: AsyncStream<Data> { client.lines }
    var diagnostics: String { client.diagnostics }
    func send(_ line: String) throws { client.send(Data(line.utf8)) }
    func closeInput() { client.close() }
    func terminate() { client.close() }
}
