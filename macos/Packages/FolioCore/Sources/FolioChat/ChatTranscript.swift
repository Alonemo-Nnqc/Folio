import Foundation
import FolioAgent

/// One part of a message, as the panel shows it and as it is stored (chatMessage.content, the same JSON on Windows).
public enum ChatBlock: Sendable, Hashable {
    case text(String)
    /// The agent's thinking; `seconds` once it is over.
    case thought(String, seconds: Double?)
    case tool(ChatToolCall)
    case plan([ChatPlanEntry])
    /// A permission card; `answer` is nil while it waits.
    case permission(id: String, call: ChatToolCall, answer: ChatPermissionAnswer?)
    /// Text the user selected in the reader, with its page.
    case quote(String, page: Int?, label: String?)
    /// Context added to the chat with this message (labels).
    case context([String])
    case error(ChatFailure.Kind, String)
    /// The user stopped the answer here.
    case stopped
}

/// Who wrote an answer (CHAT-16): a chat can move between agents, models and levels.
public struct ChatAuthor: Sendable, Hashable {
    /// `LocalAgent.rawValue`.
    public var agent: String
    public var model: String?
    public var effort: String?

    public init(agent: String, model: String? = nil, effort: String? = nil) {
        self.agent = agent
        self.model = model
        self.effort = effort
    }
}

public struct ChatMessage: Sendable, Hashable, Identifiable {
    public enum Role: String, Sendable { case user, assistant }

    public var id: String
    public var role: Role
    public var blocks: [ChatBlock]
    public var date: Date
    public var usage: ChatUsage?
    /// Still being written by the agent.
    public var isStreaming: Bool
    /// An answer's agent, model and level.
    public var author: ChatAuthor?

    public init(id: String = UUID().uuidString, role: Role, blocks: [ChatBlock] = [], date: Date = Date(),
                usage: ChatUsage? = nil, isStreaming: Bool = false, author: ChatAuthor? = nil) {
        self.id = id
        self.role = role
        self.blocks = blocks
        self.date = date
        self.usage = usage
        self.isStreaming = isStreaming
        self.author = author
    }

    /// It says something (not only what was done, or that it failed).
    public var hasWords: Bool {
        blocks.contains { if case .text(let text) = $0 { !text.allSatisfy(\.isWhitespace) } else { false } }
    }

    /// The message's words only (for copying, history and search).
    public var plainText: String {
        blocks.compactMap { block -> String? in
            switch block {
            case .text(let text): text
            case .quote(let text, let page, _): "> " + text.replacingOccurrences(of: "\n", with: "\n> ") + (page.map { " (p.\($0))" } ?? "")
            default: nil
            }
        }.joined(separator: "\n\n")
    }
}

/// Folds a driver's events into the message being written.
public struct ChatReducer {
    private var thoughtStarted: Date?

    public init() {}

    public mutating func apply(_ event: ChatEvent, to message: inout ChatMessage, now: Date = Date()) {
        switch event {
        case .messageChunk(let text):
            closeThought(&message, now: now)
            if case .text(let previous)? = message.blocks.last {
                message.blocks[message.blocks.count - 1] = .text(previous + text)
            } else if !text.isEmpty {
                message.blocks.append(.text(text))
            }
        case .thoughtChunk(let text):
            if case .thought(let previous, nil)? = message.blocks.last {
                message.blocks[message.blocks.count - 1] = .thought(previous + text, seconds: nil)
            } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                thoughtStarted = now
                message.blocks.append(.thought(text, seconds: nil))
            }
        case .toolCall(let call):
            closeThought(&message, now: now)
            if let index = message.blocks.firstIndex(where: { if case .tool(let existing) = $0 { existing.id == call.id } else { false } }) {
                message.blocks[index] = .tool(call)
            } else {
                message.blocks.append(.tool(call))
            }
        case .toolCallUpdate(let patch):
            for index in message.blocks.indices {
                switch message.blocks[index] {
                case .tool(let call) where call.id == patch.id:
                    message.blocks[index] = .tool(patch.applied(to: call))
                case .permission(let id, let call, let answer) where call.id == patch.id:
                    message.blocks[index] = .permission(id: id, call: patch.applied(to: call), answer: answer)
                default:
                    break
                }
            }
        case .plan(let entries):
            if let index = message.blocks.firstIndex(where: { if case .plan = $0 { true } else { false } }) {
                message.blocks[index] = .plan(entries)
            } else {
                message.blocks.append(.plan(entries))
            }
        case .permission(let request):
            closeThought(&message, now: now)
            message.blocks.append(.permission(id: request.id, call: request.toolCall, answer: nil))
        case .usage(let usage):
            var merged = message.usage ?? ChatUsage()
            if let value = usage.inputTokens { merged.inputTokens = value }
            if let value = usage.outputTokens { merged.outputTokens = value }
            if let value = usage.contextUsed { merged.contextUsed = value }
            if let value = usage.contextSize { merged.contextSize = value }
            message.usage = merged
        case .failed(let failure):
            closeThought(&message, now: now)
            message.blocks.append(.error(failure.kind, failure.message))
        case .turnEnded(let reason):
            closeThought(&message, now: now)
            // Said once, by the first word of the end: an answer that is not whole does not pass for one that is.
            if message.isStreaming {
                switch reason {
                case .endTurn: break
                case .cancelled: message.blocks.append(.stopped)
                case .maxTokens: message.blocks.append(.error(.other, String(localized: "回答达到长度上限，没有写完", bundle: .module)))
                case .maxTurns: message.blocks.append(.error(.other, String(localized: "智能体达到这次回答的步骤上限，没有做完", bundle: .module)))
                case .refusal: message.blocks.append(.error(.refused, String(localized: "智能体拒绝回答这个问题", bundle: .module)))
                }
            }
            message.isStreaming = false
            // Cards nobody answered before the turn ended were cancelled.
            for index in message.blocks.indices {
                if case .permission(let id, let call, nil) = message.blocks[index] {
                    message.blocks[index] = .permission(id: id, call: call, answer: .cancelled)
                }
            }
            for index in message.blocks.indices {
                if case .tool(var call) = message.blocks[index], call.status == .pending || call.status == .inProgress {
                    call.status = .completed
                    message.blocks[index] = .tool(call)
                }
            }
        case .sessionStarted, .commands, .configOptions, .status, .marker:
            break
        }
    }

    public mutating func answered(_ id: String, with answer: ChatPermissionAnswer, in message: inout ChatMessage) {
        for index in message.blocks.indices {
            if case .permission(id, let call, _) = message.blocks[index] {
                message.blocks[index] = .permission(id: id, call: call, answer: answer)
            }
        }
    }

    private mutating func closeThought(_ message: inout ChatMessage, now: Date) {
        guard case .thought(let text, nil)? = message.blocks.last else { return }
        let seconds = thoughtStarted.map { max(0, now.timeIntervalSince($0)) } ?? 0
        message.blocks[message.blocks.count - 1] = .thought(text, seconds: (seconds * 10).rounded() / 10)
        thoughtStarted = nil
    }
}

// MARK: Storage

extension ChatMessage {
    /// The stored JSON: `{"blocks": [...], "usage": {...}}`.
    public var storedContent: String {
        var object: [String: JSONValue] = ["blocks": .array(blocks.map(Self.encode))]
        if let usage = usageJSON { object["usage"] = usage }
        return JSONValue.object(object).encoded()
    }

    private var usageJSON: JSONValue? {
        guard let usage else { return nil }
        var value: [String: JSONValue] = [:]
        if let v = usage.inputTokens { value["inputTokens"] = .from(v) }
        if let v = usage.outputTokens { value["outputTokens"] = .from(v) }
        if let v = usage.contextUsed { value["contextUsed"] = .from(v) }
        if let v = usage.contextSize { value["contextSize"] = .from(v) }
        return .object(value)
    }

    public init(id: String, role: Role, storedContent: String, date: Date) {
        let value = (try? JSONValue.decode(storedContent)) ?? .null
        self.init(id: id, role: role, blocks: (value["blocks"]?.arrayValue ?? []).compactMap(Self.decode), date: date)
        if let usage = value["usage"] {
            self.usage = ChatUsage(inputTokens: usage["inputTokens"]?.intValue, outputTokens: usage["outputTokens"]?.intValue,
                                   contextUsed: usage["contextUsed"]?.intValue, contextSize: usage["contextSize"]?.intValue)
        }
    }

    /// What the transcript renderer (shared/agent-chat) takes: the stored blocks plus id, role, streaming and author,
    /// with the button an error offers (`errorAction`: "login", "settings", "retry" or nil) and how the author looks
    /// (`look`: its name, icon and whether the icon takes the text colour).
    public func transcriptJSON(errorAction: (ChatFailure.Kind) -> String?,
                               look: (String) -> [String: JSONValue] = { _ in [:] }) -> JSONValue {
        let encoded = blocks.map { block -> JSONValue in
            guard case .error(let kind, _) = block, case .object(var object) = Self.encode(block) else { return Self.encode(block) }
            object["action"] = errorAction(kind).map(JSONValue.string) ?? .null
            return .object(object)
        }
        var object: [String: JSONValue] = ["id": .string(id), "role": .string(role.rawValue), "blocks": .array(encoded), "streaming": .bool(isStreaming)]
        if let usage = usageJSON { object["usage"] = usage }
        // How long it has been under way.
        if isStreaming { object["since"] = .number((date.timeIntervalSince1970 * 1000).rounded()) }
        if let author {
            var value = look(author.agent)
            value["agent"] = .string(author.agent)
            value["model"] = author.model.map(JSONValue.string) ?? .null
            value["effort"] = author.effort.map(JSONValue.string) ?? .null
            object["author"] = .object(value)
        }
        return .object(object)
    }

    static func encode(_ call: ChatToolCall) -> JSONValue {
        var object: [String: JSONValue] = ["id": .string(call.id), "title": .string(call.title), "kind": .string(call.kind.rawValue),
                                           "status": .string(call.status.rawValue)]
        if let input = call.input { object["input"] = .string(input) }
        if let output = call.output { object["output"] = .string(output) }
        if !call.locations.isEmpty { object["locations"] = .array(call.locations.map(JSONValue.string)) }
        return .object(object)
    }

    static func decodeCall(_ value: JSONValue?) -> ChatToolCall {
        ChatToolCall(id: value?["id"]?.stringValue ?? UUID().uuidString, title: value?["title"]?.stringValue ?? "",
                     kind: ChatToolKind(acp: value?["kind"]?.stringValue),
                     status: ChatToolStatus(rawValue: value?["status"]?.stringValue ?? "") ?? .completed,
                     input: value?["input"]?.stringValue, output: value?["output"]?.stringValue,
                     locations: value?["locations"]?.stringList ?? [])
    }

    static let answerNames: [ChatPermissionAnswer: String] = [.allowOnce: "allow_once", .allowForChat: "allow_for_chat", .reject: "reject", .cancelled: "cancelled"]

    static func encode(_ block: ChatBlock) -> JSONValue {
        switch block {
        case .text(let text): return ["type": "text", "text": .string(text)]
        case .thought(let text, let seconds):
            return ["type": "thought", "text": .string(text), "seconds": seconds.map { .number($0) } ?? .null]
        case .tool(let call): return ["type": "tool", "call": encode(call)]
        case .plan(let entries):
            return ["type": "plan", "entries": .array(entries.map { ["content": .string($0.content), "status": .string($0.status.rawValue)] })]
        case .permission(let id, let call, let answer):
            return ["type": "permission", "id": .string(id), "call": encode(call), "answer": answer.flatMap { answerNames[$0] }.map(JSONValue.string) ?? .null]
        case .quote(let text, let page, let label):
            return ["type": "quote", "text": .string(text), "page": .from(page), "label": .from(label)]
        case .context(let labels): return ["type": "context", "labels": .array(labels.map(JSONValue.string))]
        case .error(let kind, let message): return ["type": "error", "kind": .string(kind.rawValue), "message": .string(message)]
        case .stopped: return ["type": "stopped"]
        }
    }

    static func decode(_ value: JSONValue) -> ChatBlock? {
        switch value["type"]?.stringValue {
        case "text": return .text(value["text"]?.stringValue ?? "")
        case "thought":
            if case .number(let seconds)? = value["seconds"] { return .thought(value["text"]?.stringValue ?? "", seconds: seconds) }
            return .thought(value["text"]?.stringValue ?? "", seconds: 0)
        case "tool": return .tool(decodeCall(value["call"]))
        case "plan":
            return .plan((value["entries"]?.arrayValue ?? []).map {
                ChatPlanEntry(content: $0["content"]?.stringValue ?? "", status: ChatPlanEntry.Status(rawValue: $0["status"]?.stringValue ?? "") ?? .pending)
            })
        case "permission":
            let answer = value["answer"]?.stringValue.flatMap { name in answerNames.first { $0.value == name }?.key }
            // A card stored while waiting was never answered: Folio closed meanwhile.
            return .permission(id: value["id"]?.stringValue ?? "", call: decodeCall(value["call"]), answer: answer ?? .cancelled)
        case "quote": return .quote(value["text"]?.stringValue ?? "", page: value["page"]?.intValue, label: value["label"]?.stringValue)
        case "context": return .context(value["labels"]?.stringList ?? [])
        case "error":
            return .error(ChatFailure.Kind(rawValue: value["kind"]?.stringValue ?? "") ?? .other, value["message"]?.stringValue ?? "")
        case "stopped": return .stopped
        default: return nil
        }
    }
}

/// Page citations in an answer (`[p.5]`, `[p.5 "quote"]`, `[P2 p.5 "quote"]`, several in one pair of brackets as
/// `[p.1, p.5]` or `[P1 p.2; P2 p.7]`), for the panel's links and tests. As citationPattern in shared/agent-chat.
public struct ChatCitation: Sendable, Hashable {
    public var paper: String?
    public var page: Int
    public var quote: String?

    public init(paper: String?, page: Int, quote: String?) {
        self.paper = paper
        self.page = page
        self.quote = quote
    }

    static let item = #"(?:P\d+\s+)?(?:pp?\.\s?|page\s)\d+(?:\s*[–-]\s*\d+)?(?:[,;]?\s*["“][^"”]{1,300}["”])?"#
    static let more = #"(?:P\d+\s+)?(?:(?:pp?\.\s?|page\s)?\d+)(?:\s*[–-]\s*\d+)?(?:[,;]?\s*["“][^"”]{1,300}["”])?"#
    /// One bracketed citation, with one place or several.
    public static let pattern = #"\["# + item + #"(?:\s*[,;，；、]\s*"# + more + #")*\]"#

    public static func all(in text: String) -> [ChatCitation] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).flatMap { match -> [ChatCitation] in
            guard let found = Range(match.range, in: text) else { return [] }
            return places(in: String(text[found]))
        }
    }

    /// The places of one bracketed citation; a place without a paper label takes the one before it.
    static func places(in citation: String) -> [ChatCitation] {
        let inner = citation.dropFirst().dropLast()
        var parts: [String] = []
        var current = ""
        var quoted = false
        for character in inner {
            switch character {
            case "\"": quoted.toggle()
            case "“": quoted = true
            case "”": quoted = false
            default: break
            }
            if !quoted, ",;，；、".contains(character) {
                parts.append(current)
                current = ""
                continue
            }
            current.append(character)
        }
        parts.append(current)
        guard let place = try? NSRegularExpression(pattern: #"^(?:(P\d+)\s+)?(?:pp?\.\s?|page\s)?(\d+)(?:\s*[–-]\s*\d+)?(?:\s*["“]([^"”]{1,300})["”])?$"#, options: [.caseInsensitive]),
              let quoteOnly = try? NSRegularExpression(pattern: #"^["“]([^"”]{1,300})["”]$"#) else { return [] }
        var result: [ChatCitation] = []
        var label: String?
        for raw in parts {
            let part = raw.trimmingCharacters(in: .whitespaces)
            let whole = NSRange(part.startIndex..., in: part)
            func group(_ match: NSTextCheckingResult, _ index: Int) -> String? {
                Range(match.range(at: index), in: part).map { String(part[$0]) }
            }
            if let match = quoteOnly.firstMatch(in: part, range: whole), !result.isEmpty {
                if result[result.count - 1].quote == nil { result[result.count - 1].quote = group(match, 1) }
                continue
            }
            guard let match = place.firstMatch(in: part, range: whole), let page = group(match, 2).flatMap(Int.init) else { continue }
            if let paper = group(match, 1) { label = paper.uppercased() }
            result.append(ChatCitation(paper: label, page: page, quote: group(match, 3)))
        }
        return result
    }
}
