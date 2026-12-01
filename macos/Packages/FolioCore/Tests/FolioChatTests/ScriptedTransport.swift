import Foundation
import FolioAgent
@testable import FolioChat

/// Replays a conversation recorded from a real agent (Fixtures/*.jsonl, `{"dir": "in"|"out", "message": …}`): when
/// the driver sends something, the transport answers with what the agent sent after the matching recorded message.
/// Ids are mapped from the recording to the driver's own; a message the recording lacks gets an error reply.
final class ScriptedTransport: ChatTransport, @unchecked Sendable {
    struct Record { let incoming: Bool; let message: JSONValue }

    let lines: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var records: [Record]
    private var consumed: Set<Int> = []
    /// Recorded request id → the driver's id for the same request.
    private var ids: [String: JSONValue] = [:]
    private(set) var sent: [JSONValue] = []
    var diagnostics: String = ""

    init(fixture name: String) throws {
        let url = Bundle.module.url(forResource: name, withExtension: "jsonl", subdirectory: "Fixtures")!
        let text = try String(contentsOf: url, encoding: .utf8)
        records = try text.split(separator: "\n").map { line in
            let value = try JSONValue.decode(String(line))
            return Record(incoming: value["dir"]?.stringValue == "in", message: value["message"] ?? .null)
        }
        var continuation: AsyncStream<Data>.Continuation!
        lines = AsyncStream(bufferingPolicy: .unbounded) { continuation = $0 }
        self.continuation = continuation
        // What the agent says before anything is asked.
        emit(after: -1)
    }

    /// What identifies a message for matching: the method, the record type, or "response:<id>".
    private static func key(_ message: JSONValue) -> String {
        if let method = message["method"]?.stringValue { return method }
        if let type = message["type"]?.stringValue {
            if type == "control_request" { return "control:" + (message["request"]?["subtype"]?.stringValue ?? "") }
            if type == "control_response" { return "control_response:" + (message["response"]?["request_id"]?.stringValue ?? "") }
            if type == "extension_ui_response" { return "ui:" + (message["id"]?.stringValue ?? "") }
            return type
        }
        if let event = message["event"]?.stringValue { return "event:" + event }
        if let id = message["id"] { return "response:" + (id.stringValue ?? id.encoded()) }
        return "?"
    }

    private static func requestID(_ message: JSONValue) -> String? {
        if message["method"] != nil, let id = message["id"] { return id.stringValue ?? id.encoded() }
        if message["type"]?.stringValue == "control_request" { return message["request_id"]?.stringValue }
        if let type = message["type"]?.stringValue, type != "response", type != "extension_ui_response", let id = message["id"]?.stringValue { return id }
        return nil
    }

    func send(_ line: String) throws {
        let message = try JSONValue.decode(line)
        let key = Self.key(message)
        let match: Int? = lock.withLock {
            sent.append(message)
            guard let index = records.indices.first(where: { !consumed.contains($0) && records[$0].incoming && Self.key(records[$0].message) == key }) else { return nil }
            consumed.insert(index)
            if let recorded = Self.requestID(records[index].message), let actual = message["id"] ?? message["request_id"] { ids[recorded] = actual }
            return index
        }
        guard let match else {
            reject(message)
            return
        }
        emit(after: match)
    }

    /// The agent's records between `index` and the next recorded client message, with ids mapped to the driver's.
    private func emit(after index: Int) {
        let out: [JSONValue] = lock.withLock {
            var out: [JSONValue] = []
            var next = index + 1
            while next < records.count, !records[next].incoming {
                if !consumed.contains(next) {
                    consumed.insert(next)
                    out.append(mapped(records[next].message))
                }
                next += 1
            }
            return out
        }
        for message in out { continuation.yield(Data(message.encoded().utf8)) }
    }

    private func mapped(_ message: JSONValue) -> JSONValue {
        guard case .object(var object) = message else { return message }
        if object["method"] == nil, let id = object["id"], let actual = ids[id.stringValue ?? id.encoded()] {
            object["id"] = actual
        }
        if object["type"]?.stringValue == "control_response", case .object(var response)? = object["response"],
           let id = response["request_id"]?.stringValue, let actual = ids[id] {
            response["request_id"] = actual
            object["response"] = .object(response)
        }
        if object["type"]?.stringValue == "response", let id = object["id"]?.stringValue, let actual = ids[id] {
            object["id"] = actual
        }
        return .object(object)
    }

    /// A request the recording does not have: answered with an error, as an agent would for an unknown method.
    private func reject(_ message: JSONValue) {
        if message["method"] != nil, let id = message["id"] {
            continuation.yield(Data(JSONValue(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "not recorded"]]).encoded().utf8))
        } else if message["type"]?.stringValue != nil, let id = message["id"], message["type"]?.stringValue != "extension_ui_response" {
            continuation.yield(Data(JSONValue(["type": "response", "id": id, "success": false, "error": "not recorded"]).encoded().utf8))
        }
    }

    func closeInput() {}

    func terminate() { continuation.finish() }

    /// Ends the agent's output, as if it exited.
    func end() { continuation.finish() }
}

extension JSONValue {
    init(_ object: [String: JSONValue]) { self = .object(object) }
}

/// Collects a driver's events in order.
final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [ChatEvent] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<ChatEvent>) {
        task = Task { [weak self] in
            for await event in stream { self?.lock.withLock { self?.events.append(event) } }
        }
    }

    var all: [ChatEvent] { lock.withLock { events } }

    var text: String {
        all.compactMap { if case .messageChunk(let text) = $0 { text } else { nil } }.joined()
    }

    var thoughts: String {
        all.compactMap { if case .thoughtChunk(let text) = $0 { text } else { nil } }.joined()
    }

    var toolCalls: [ChatToolCall] {
        all.compactMap { if case .toolCall(let call) = $0 { call } else { nil } }
    }

    var permissions: [ChatPermissionRequest] {
        all.compactMap { if case .permission(let request) = $0 { request } else { nil } }
    }

    var options: [ChatConfigOption] {
        all.compactMap { if case .configOptions(let options) = $0 { options } else { nil } }.last ?? []
    }

    var sessionIDs: [String] {
        all.compactMap { if case .sessionStarted(let id) = $0 { id } else { nil } }
    }

    /// Waits until `condition` holds (events arrive on another task).
    func wait(_ seconds: Double = 5, until condition: @escaping ([ChatEvent]) -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition(all) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition(all)
    }
}
