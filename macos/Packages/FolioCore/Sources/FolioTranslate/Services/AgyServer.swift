import Foundation

/// The one `agy` process Folio runs (`agy acp`, Agent Client Protocol over stdio), shared by every translation batch, every
/// chat and the model list, each in a session of its own.
///
/// Every agy process signs in by itself: it reads the login from the keychain, and an expired one is renewed and written
/// back. Folio used to start one process per batch, eight at a time, next to the chat's and `agy models`; several then
/// renewed the same login in the same second and wrote it back over each other ("Keyring SaveToken failed"), some ended by
/// Folio while at it, and agy was signed out. So: one process, one sign-in, and it is never killed. It ends by itself when
/// its input closes, which is also what happens when Folio quits.
public final class AgyServer: @unchecked Sendable {
    typealias Message = [String: Any]

    /// The pipe to the process; tests put a script in its place.
    struct Link {
        var send: (Data) throws -> Void
        var closeInput: () -> Void
    }
    /// Starts the process: `line` gets each line it writes, `end` its end with the tail of its stderr.
    typealias Launcher = (_ line: @escaping @Sendable (Data) -> Void, _ end: @escaping @Sendable (String) -> Void) throws -> Link

    private enum State { case stopped, starting, ready, stopping }
    private struct Pending { weak var client: Client?; var id: Any; var method: String; var session: String? }

    private let launcher: Launcher
    private let idleSeconds: Double
    private let queue = DispatchQueue(label: "folio.agy-server")
    private var state = State.stopped
    private var link: Link?
    /// Counts processes: what an ended one still says is not the next one's.
    private var run = 0
    private var initialized: Message = [:]
    private var nextID = 1
    private var pending: [Int: Pending] = [:]
    private var clients: [ObjectIdentifier: Client] = [:]
    private var sessions: [String: ObjectIdentifier] = [:]
    /// What clients sent before the process was ready.
    private var waiting: [(client: Client, message: Message)] = []
    /// Said about a session whose `session/new` has not been answered yet.
    private var early: [String: [Message]] = [:]
    private var idle: DispatchWorkItem?
    /// The sign-in was refused: a later client gets a new process, which reads the login again.
    private var signInFailed = false

    init(idleSeconds: Double = 90, launcher: @escaping Launcher) {
        self.idleSeconds = idleSeconds
        self.launcher = launcher
    }

    // MARK: One per executable

    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: [String: AgyServer] = [:]
    nonisolated(unsafe) private static var supported: [String: Bool] = [:]

    public static func shared(_ executable: URL) -> AgyServer {
        let path = executable.resolvingSymlinksInPath().path
        return lock.withLock {
            if let server = servers[path] { return server }
            let server = AgyServer(launcher: processLauncher(executable))
            servers[path] = server
            return server
        }
    }

    /// This version of agy has `agy acp` (older ones answer one prompt per process). Asked of its help, which does not sign
    /// in, once per copy of the file.
    public static func isSupported(_ executable: URL) async -> Bool {
        let file = executable.resolvingSymlinksInPath()
        let changed = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(file.path)|\(changed)"
        if let known = lock.withLock({ supported[key] }) { return known }
        // It prints its help to stderr.
        let found = await Task.detached {
            CommandProbe.run(executable.path, ["acp", "--help"], environment: LocalProcess.environment(), timeout: 15)?.output.contains("Agent Client Protocol") == true
        }.value
        lock.withLock { supported[key] = found }
        return found
    }

    /// The whole reason for this class is in how the process ends: its input closes and it leaves by itself, after saving
    /// what it has to. `--dangerously-skip-permissions=false`: it asks before it writes or runs anything (its default here
    /// is not to).
    private static func processLauncher(_ executable: URL) -> Launcher {
        { line, end in
            let folder = FileManager.default.temporaryDirectory.appending(path: "folio-agy", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let process = Process()
            process.executableURL = executable
            process.arguments = ["acp", "--dangerously-skip-permissions=false"]
            process.environment = LocalProcess.environment()
            process.currentDirectoryURL = folder
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = stderr
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            let output = LineBuffer(), errors = LineBuffer()
            let drained = DispatchGroup()
            drained.enter()
            stdout.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else {
                    handle.readabilityHandler = nil
                    drained.leave()
                    return
                }
                output.lines(adding: chunk).forEach(line)
            }
            stderr.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty { handle.readabilityHandler = nil } else { errors.keepTail(chunk) }
            }
            process.terminationHandler = { _ in
                DispatchQueue.global().async {
                    // A helper it left running may hold the pipe open: its last words are not awaited for long.
                    _ = drained.wait(timeout: .now() + 1)
                    end(errors.text)
                }
            }
            try process.run()
            // Writes wait while the pipe is full: not on the queue everything else goes through.
            let writing = DispatchQueue(label: "folio.agy-server.input")
            let input = stdin.fileHandleForWriting
            return Link(send: { data in writing.async { try? input.write(contentsOf: data) } },
                        closeInput: { writing.async { try? input.close() } })
        }
    }

    // MARK: Clients

    /// One user of the process: its own JSON-RPC ids and its own sessions, as if it had the process to itself.
    public final class Client: @unchecked Sendable {
        /// What the process says to this client, one JSON message per element; ends with the process or with `close`.
        public let lines: AsyncStream<Data>
        fileprivate let output: AsyncStream<Data>.Continuation
        fileprivate let server: AgyServer
        fileprivate var closed = false
        private let lock = NSLock()
        private var _diagnostics = ""

        fileprivate init(_ server: AgyServer) {
            self.server = server
            var continuation: AsyncStream<Data>.Continuation!
            lines = AsyncStream(bufferingPolicy: .unbounded) { continuation = $0 }
            output = continuation
        }

        deinit { output.finish() }

        /// The end of the process's stderr, once it has ended.
        public fileprivate(set) var diagnostics: String {
            get { lock.withLock { _diagnostics } }
            set { lock.withLock { _diagnostics = newValue } }
        }

        public func send(_ line: Data) {
            guard let message = (try? JSONSerialization.jsonObject(with: line)) as? Message else { return }
            server.queue.async { self.server.receive(message, from: self) }
        }

        /// Ends this client's sessions; the process goes on for the others.
        public func close() { server.queue.async { self.server.leave(self) } }
    }

    public func connect() -> Client {
        let client = Client(self)
        queue.async { [self] in
            idle?.cancel()
            idle = nil
            clients[ObjectIdentifier(client)] = client
            // Nobody else is using it, and it could not sign in: the user may have signed in since.
            if signInFailed, clients.count == 1, state == .ready { stop() }
            if state == .stopped { start() }
        }
        return client
    }

    // MARK: The process (everything below runs on `queue`)

    private func start() {
        state = .starting
        signInFailed = false
        run += 1
        let run = run
        do {
            link = try launcher({ [weak self] line in self?.queue.async { self?.handle(line, run: run) } },
                                { [weak self] errors in self?.queue.async { self?.ended(errors, run: run) } })
        } catch {
            return ended(error.localizedDescription, run: run)
        }
        // Folio's own: the clients' are answered from its result. agy reads files itself.
        write(["jsonrpc": "2.0", "id": 0, "method": "initialize", "params": [
            "protocolVersion": 1,
            "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
            "clientInfo": ["name": "folio", "title": "Folio", "version": "1"],
        ] as Message])
    }

    private func stop() {
        guard state == .ready || state == .starting else { return }
        state = .stopping
        link?.closeInput()
    }

    private func ended(_ errors: String, run: Int) {
        guard run == self.run, state != .stopped else { return }
        let expected = state == .stopping
        state = .stopped
        link = nil
        pending = [:]
        early = [:]
        let lost = sessions
        sessions = [:]
        // Asked to end, and a client came meanwhile: the next process starts only now that this one has gone.
        if expected, !clients.isEmpty, lost.isEmpty { return start() }
        waiting = []
        for client in clients.values {
            client.diagnostics = errors
            client.closed = true
            client.output.finish()
        }
        clients = [:]
    }

    private func write(_ message: Message) {
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        try? link?.send(data)
    }

    private func deliver(_ message: Message, to client: Client) {
        guard !client.closed, let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return }
        client.output.yield(data)
    }

    // MARK: From a client

    private func receive(_ message: Message, from client: Client) {
        guard !client.closed else { return }
        guard state == .ready else { return waiting.append((client, message)) }
        forward(message, from: client)
    }

    private func forward(_ message: Message, from client: Client) {
        guard let method = message["method"] as? String else { return write(message) }  // an answer to agy's question
        guard let id = message["id"] else { return write(message) }
        if method == "initialize" {
            var answer = initialized
            answer["id"] = id
            return deliver(answer, to: client)
        }
        let session = (message["params"] as? Message)?["sessionId"] as? String
        if let session, method == "session/load" || method == "session/resume" { sessions[session] = ObjectIdentifier(client) }
        let own = nextID
        nextID += 1
        pending[own] = Pending(client: client, id: id, method: method, session: session)
        var sent = message
        sent["id"] = own
        write(sent)
    }

    private func leave(_ client: Client) {
        guard !client.closed else { return }
        client.closed = true
        client.output.finish()
        let key = ObjectIdentifier(client)
        clients[key] = nil
        waiting.removeAll { $0.client === client }
        for (session, owner) in sessions where owner == key {
            sessions[session] = nil
            if pending.values.contains(where: { $0.session == session && $0.method == "session/prompt" }) {
                write(["jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": session]])
            }
            end(session: session)
        }
        guard clients.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.clients.isEmpty else { return }
            self.stop()
        }
        idle = work
        // After a failed sign-in there is nothing to keep it for.
        queue.asyncAfter(deadline: .now() + (signInFailed ? 0 : idleSeconds), execute: work)
    }

    private func end(session: String) {
        let own = nextID
        nextID += 1
        pending[own] = Pending(client: nil, id: own, method: "session/close", session: session)
        write(["jsonrpc": "2.0", "id": own, "method": "session/close", "params": ["sessionId": session]])
    }

    // MARK: From the process

    private func handle(_ line: Data, run: Int) {
        guard run == self.run, let message = (try? JSONSerialization.jsonObject(with: line)) as? Message else { return }
        if let method = message["method"] as? String {
            let session = (message["params"] as? Message)?["sessionId"] as? String
            if let client = session.flatMap({ sessions[$0] }).flatMap({ clients[$0] }) { return deliver(message, to: client) }
            if message["id"] != nil {
                // A question nobody is there to answer is refused.
                return refuse(message, method: method)
            }
            if let session, pending.values.contains(where: { $0.method == "session/new" }), early[session, default: []].count < 64 {
                early[session, default: []].append(message)
            }
            return
        }
        guard let id = message["id"] as? Int else { return }
        if id == 0, state == .starting {
            initialized = message
            state = .ready
            let held = waiting
            waiting = []
            for (client, message) in held where !client.closed { forward(message, from: client) }
            return
        }
        guard let asked = pending.removeValue(forKey: id) else { return }
        if let error = message["error"] as? Message, Self.isSignIn(error) { signInFailed = true }
        let created = asked.method == "session/new" ? (message["result"] as? Message)?["sessionId"] as? String : nil
        // What was said about sessions nobody is waiting for any more is dropped.
        defer { if !pending.values.contains(where: { $0.method == "session/new" }) { early = [:] } }
        guard let client = asked.client, !client.closed else {
            if let created { end(session: created) }
            return
        }
        if let created { sessions[created] = ObjectIdentifier(client) }
        var answer = message
        answer["id"] = asked.id
        deliver(answer, to: client)
        if let created { early.removeValue(forKey: created)?.forEach { deliver($0, to: client) } }
    }

    private func refuse(_ message: Message, method: String) {
        var answer: Message = ["jsonrpc": "2.0", "id": message["id"]!]
        if method == "session/request_permission" { answer["result"] = ["outcome": ["outcome": "cancelled"]] }
        else { answer["error"] = ["code": -32601, "message": "Method not found"] as Message }
        write(answer)
    }

    private static func isSignIn(_ error: Message) -> Bool {
        if error["code"] as? Int == -32000 { return true }
        let text = error["message"] as? String ?? ""
        return text.range(of: #"(?i)authenticat|sign(ed)? ?in|log(ged)? ?in|oauth|unauthori[sz]ed|\b401\b"#, options: .regularExpression) != nil
    }
}

/// Bytes into lines; also keeps the tail of a stderr.
private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func lines(adding chunk: Data) -> [Data] {
        lock.withLock {
            data.append(chunk)
            var lines: [Data] = []
            while let newline = data.firstIndex(of: 0x0A) {
                let line = data[data.startIndex..<newline]
                if !line.isEmpty { lines.append(Data(line)) }
                data = Data(data[data.index(after: newline)...])
            }
            return lines
        }
    }

    func keepTail(_ chunk: Data) { lock.withLock { data = Data((data + chunk).suffix(16_384)) } }
    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}

// MARK: - One question, one answer

/// A session for one question: what a translation batch needs. Nothing it might ask permission for is allowed.
struct AgyQuestion {
    var server: AgyServer

    /// At most this many questions at once, over every paper being translated: one account answers them all.
    static let atOnce = 4
    private static let room = AsyncSemaphore(atOnce)

    func ask(_ prompt: String, model: String?, effort: String?, folder: URL, timeout: Double) async throws -> String {
        try await Self.room.wait()
        defer { Self.room.signal() }
        let client = server.connect()
        defer { client.close() }
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { try await Self.converse(client, prompt: prompt, model: model, effort: effort, folder: folder) }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw ProviderError(kind: .network, detail: "timed out after \(Int(timeout)) s")
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    /// The models the account offers, by the ids `agy models` prints.
    func models(folder: URL) async throws -> [String] {
        let client = server.connect()
        defer { client.close() }
        var talk = Talk(client)
        let session = try await talk.request("session/new", ["cwd": folder.path, "mcpServers": [Any]()])
        let list = ((session["models"] as? [String: Any])?["availableModels"] as? [[String: Any]] ?? []).compactMap { $0["modelId"] as? String }
        return list.isEmpty ? Talk.option("model", in: session).values : list
    }

    private static func converse(_ client: AgyServer.Client, prompt: String, model: String?, effort: String?, folder: URL) async throws -> String {
        var talk = Talk(client)
        let session = try await talk.request("session/new", ["cwd": folder.path, "mcpServers": [Any]()])
        guard let id = session["sessionId"] as? String else { throw ProviderError(kind: .process, detail: "agy opened no session") }
        if let model { _ = try await talk.request("session/set_model", ["sessionId": id, "modelId": model]) }
        else if let effort, !effort.isEmpty {
            let levels = Talk.option("thought_level", in: session)
            // A level this version does not have ("max"): the highest it has.
            if let option = levels.id, let level = levels.values.contains(effort) ? effort : levels.values.last {
                _ = try await talk.request("session/set_config_option", ["sessionId": id, "configId": option, "value": level])
            }
        }
        talk.text = ""
        let answer = try await talk.request("session/prompt", ["sessionId": id, "prompt": [["type": "text", "text": prompt]]])
        if answer["stopReason"] as? String == "refusal" { throw ProviderError(kind: .refused, detail: "declined: " + String(talk.text.prefix(300))) }
        return talk.text
    }

    /// Requests one after another; the answer's text gathers in `text` meanwhile.
    private struct Talk {
        let client: AgyServer.Client
        var lines: AsyncStream<Data>.Iterator
        var next = 1
        var text = ""

        init(_ client: AgyServer.Client) {
            self.client = client
            lines = client.lines.makeAsyncIterator()
        }

        private func send(_ message: [String: Any]) {
            if let data = try? JSONSerialization.data(withJSONObject: message) { client.send(data) }
        }

        mutating func request(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
            let id = next
            next += 1
            send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
            while let line = await lines.next() {
                guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                if let asked = message["method"] as? String {
                    let body = message["params"] as? [String: Any] ?? [:]
                    if let question = message["id"] {
                        send(Self.refusal(of: asked, body, id: question))
                    } else if let update = body["update"] as? [String: Any], update["sessionUpdate"] as? String == "agent_message_chunk",
                              let content = update["content"] as? [String: Any] {
                        text += content["text"] as? String ?? ""
                    }
                    continue
                }
                guard message["id"] as? Int == id else { continue }
                if let error = message["error"] as? [String: Any] {
                    let details = (error["data"] as? [String: Any])?["details"] as? String
                    let said = [error["message"] as? String, details].compactMap { $0 }.joined(separator: ": ")
                    throw ProviderError(kind: .process, detail: (error["code"] as? Int == -32000 ? "authentication required: " : "") + said)
                }
                return message["result"] as? [String: Any] ?? [:]
            }
            try Task.checkCancellation()
            throw ProviderError(kind: .process, detail: "agy ended: " + client.diagnostics.suffix(1500))
        }

        /// A translation needs no tools: the option that says no, else the question is cancelled.
        static func refusal(of method: String, _ params: [String: Any], id: Any) -> [String: Any] {
            guard method == "session/request_permission" else {
                return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"] as [String: Any]]
            }
            let options = params["options"] as? [[String: Any]] ?? []
            let no = options.first { ($0["kind"] as? String ?? "").hasPrefix("reject") }?["optionId"] as? String
            let outcome: [String: Any] = no.map { ["outcome": "selected", "optionId": $0] } ?? ["outcome": "cancelled"]
            return ["jsonrpc": "2.0", "id": id, "result": ["outcome": outcome]]
        }

        static func option(_ category: String, in session: [String: Any]) -> (id: String?, values: [String]) {
            let option = (session["configOptions"] as? [[String: Any]] ?? []).first { $0["category"] as? String == category }
            return (option?["id"] as? String, (option?["options"] as? [[String: Any]] ?? []).compactMap { $0["value"] as? String })
        }
    }
}

/// Room for a number of things at once; the rest wait their turn, or leave it when cancelled.
final class AsyncSemaphore: @unchecked Sendable {
    private let lock = NSLock()
    private var free: Int
    private var queue: [(id: UUID, resume: CheckedContinuation<Void, Error>)] = []

    init(_ count: Int) { free = count }

    func wait() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if free > 0 {
                    free -= 1
                    lock.unlock()
                    continuation.resume()
                } else {
                    queue.append((id, continuation))
                    lock.unlock()
                }
            }
        } onCancel: {
            let left = lock.withLock { queue.firstIndex { $0.id == id }.map { queue.remove(at: $0).resume } }
            left?.resume(throwing: CancellationError())
        }
    }

    func signal() {
        let next: CheckedContinuation<Void, Error>? = lock.withLock {
            if queue.isEmpty { free += 1; return nil }
            return queue.removeFirst().resume
        }
        next?.resume()
    }
}
