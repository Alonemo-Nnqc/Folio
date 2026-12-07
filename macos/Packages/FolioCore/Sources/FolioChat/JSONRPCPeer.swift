import Foundation
import FolioAgent

/// An error the other side returned for a request.
public struct RPCError: Error, LocalizedError, Sendable, Hashable {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public var errorDescription: String? {
        if let details = data?["details"]?.stringValue ?? data?["message"]?.stringValue, !details.isEmpty { return details }
        return message
    }

    static let methodNotFound = RPCError(code: -32601, message: "Method not found")
    static let closed = RPCError(code: -32099, message: "the agent has ended")
}

/// JSON-RPC 2.0 in both directions over one newline-delimited stream: Folio asks the agent (prompt, cancel) and the
/// agent asks Folio (read a file, may I run this). Requests are answered concurrently; responses are matched by id.
public actor JSONRPCPeer {
    public typealias RequestHandler = @Sendable (_ method: String, _ params: JSONValue) async throws -> JSONValue
    public typealias NotificationHandler = @Sendable (_ method: String, _ params: JSONValue) async -> Void

    private let transport: ChatTransport
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var onRequest: RequestHandler = { _, _ in throw RPCError.methodNotFound }
    private var onNotification: NotificationHandler = { _, _ in }
    private var reader: Task<Void, Never>?
    private var closed = false
    /// Notifications are handled in order, one after another, so streamed text keeps its order.
    private var notificationChain: Task<Void, Never>?

    public init(transport: ChatTransport) {
        self.transport = transport
    }

    /// Starts reading. `onEnd` runs once when the agent's output ends.
    public func start(onRequest: @escaping RequestHandler, onNotification: @escaping NotificationHandler,
                      onEnd: @escaping @Sendable () async -> Void = {}) {
        self.onRequest = onRequest
        self.onNotification = onNotification
        let lines = transport.lines
        reader = Task { [weak self] in
            for await line in lines {
                guard let self else { return }
                await self.receive(line)
            }
            await self?.finish()
            await onEnd()
        }
    }

    public func request(_ method: String, _ params: JSONValue = .object([:])) async throws -> JSONValue {
        guard !closed else { throw RPCError.closed }
        let id = nextID
        nextID += 1
        let message: JSONValue = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params]
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do {
                try transport.send(message.wireLine)
            } catch {
                pending[id] = nil
                continuation.resume(throwing: error)
            }
        }
    }

    public func notify(_ method: String, _ params: JSONValue = .object([:])) {
        guard !closed else { return }
        let message: JSONValue = ["jsonrpc": "2.0", "method": .string(method), "params": params]
        try? transport.send(message.wireLine)
    }

    /// Stops reading and fails what is still waiting.
    public func close() {
        reader?.cancel()
        finish()
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        let waiting = pending
        pending = [:]
        for continuation in waiting.values { continuation.resume(throwing: RPCError.closed) }
    }

    private func receive(_ line: Data) {
        guard let message = try? JSONValue.decode(line), case .object(let object) = message else { return }
        let method = object["method"]?.stringValue
        if let method {
            let params = object["params"] ?? .object([:])
            if let id = object["id"], id != .null {
                let handler = onRequest
                let transport = self.transport
                Task {
                    let reply: JSONValue
                    do {
                        let result = try await handler(method, params)
                        reply = ["jsonrpc": "2.0", "id": id, "result": result]
                    } catch let error as RPCError {
                        var body: [String: JSONValue] = ["code": .number(Double(error.code)), "message": .string(error.message)]
                        if let data = error.data { body["data"] = data }
                        reply = ["jsonrpc": "2.0", "id": id, "error": .object(body)]
                    } catch {
                        reply = ["jsonrpc": "2.0", "id": id, "error": ["code": -32603, "message": .string(error.localizedDescription)]]
                    }
                    try? transport.send(reply.wireLine)
                }
            } else {
                let handler = onNotification
                let previous = notificationChain
                notificationChain = Task {
                    await previous?.value
                    await handler(method, params)
                }
            }
            return
        }
        guard let id = object["id"]?.intValue, let continuation = pending.removeValue(forKey: id) else { return }
        if case .object(let error)? = object["error"] {
            continuation.resume(throwing: RPCError(code: error["code"]?.intValue ?? -32603,
                                                   message: error["message"]?.stringValue ?? "error",
                                                   data: error["data"]))
        } else {
            continuation.resume(returning: object["result"] ?? .null)
        }
    }

    /// Waits until every notification received so far has been handled (a turn's last text before its end).
    public func drainNotifications() async {
        await notificationChain?.value
    }
}
