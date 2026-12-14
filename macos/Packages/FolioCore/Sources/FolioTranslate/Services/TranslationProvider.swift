import Foundation

/// A term and its fixed translation.
public struct GlossaryEntry: Sendable, Hashable, Codable {
    public var source: String
    public var target: String

    public init(source: String, target: String) {
        self.source = source
        self.target = target
    }
}

/// What every request knows about the paper being translated.
struct TranslationContext: Sendable {
    var sourceLanguage: String
    var targetLanguage: String
    var title: String?
    var summary: String?
    var glossary: [GlossaryEntry]
    /// For the words in the paper's figures: the captions of those figures.
    var figureCaptions: [String] = []
}

/// One text to translate and what kind of text it is.
struct TranslationItem: Sendable, Hashable {
    var text: String
    var kind: BlockKind

    var isShort: Bool { kind == .heading || kind == .tableCell || kind == .title || kind == .figure }
}

/// How a provider likes its work: how much text per request and how many requests at once.
struct ProviderLimits: Sendable {
    var batchCharacters: Int
    var batchItems: Int
    var concurrency: Int
    /// Sends the paper's title, abstract and glossary with each batch (large language models).
    var usesContext: Bool
    /// What a request usually takes, until this job has measured it: to keep progress moving while requests run.
    var startupSeconds: Double = 1.5
    var secondsPerCharacter: Double = 0.01
}

/// A translation backend.
protocol TranslationProvider: Sendable {
    var limits: ProviderLimits { get }
    /// Translations of `items`, in order.
    func translate(_ items: [TranslationItem], context: TranslationContext) async throws -> [String]
    /// Terms of the field with their translations, from an excerpt of the paper (large language models only).
    func extractTerms(from excerpt: String, context: TranslationContext) async throws -> [GlossaryEntry]
    /// Gets the first request ready without sending any text: the connection to the service opened (DNS, TCP, TLS) and
    /// any token fetched. Failures are ignored; the request itself will say what went wrong.
    func prewarm() async
    /// The model that answers, for the log (nil where the service has none to name).
    var modelName: String? { get }
}

extension TranslationProvider {
    func extractTerms(from excerpt: String, context: TranslationContext) async throws -> [GlossaryEntry] { [] }
    func prewarm() async {}
    var modelName: String? { nil }
}

/// Why a request failed. `description` is what the error classifier reads.
struct ProviderError: Error, LocalizedError, Sendable {
    /// `agentSetup`: the agent cannot work until the user does something (signs in, chooses a model, updates it).
    /// `refused`: the service's content review would not translate this text.
    /// `truncated`: the reply was cut off at the model's output limit; the same request would be cut off again, half
    /// of it may fit.
    enum Kind: Sendable, Equatable { case http(Int), network, invalidResponse, cancelled, process, agentSetup, refused, truncated }
    var kind: Kind
    var detail: String
    var host: String?

    var errorDescription: String? { detail }

    /// Worth trying again: rate limits, server errors, dropped connections, unreadable replies.
    var isRetryable: Bool {
        guard retryAllowed else { return false }
        return switch kind {
        case .http(let status): status == 429 || status == 408 || status >= 500
        case .network, .invalidResponse, .process: true
        case .cancelled, .agentSetup, .refused, .truncated: false
        }
    }

    /// What services say when their content review stops a text (not a problem with the request or the account).
    static func isContentRefusal(_ text: String) -> Bool {
        text.range(of: #"content[_ \-]?(filter|policy|management|moderation|risk|safety)|data_inspection_failed|inappropriate[_ ]content|sensitive[_ ]words?|content exists risk|responsible ?ai|policy violation|violat(es|ion)[^\n]{0,40}(policy|guidelines|usage)|prohibited content|blocked (by|due to)[^\n]{0,30}(safety|policy|moderation)|finish_reason"?\s*[:=]\s*"?(content_filter|safety)|内容(审核|安全|风险)|敏感(词|内容|信息)|不合规|违规"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A model declining in words instead of translating.
    static func isDecline(_ reply: String) -> Bool {
        reply.trimmingCharacters(in: .whitespacesAndNewlines)
            .range(of: #"^(I('m| am) sorry|I can(no|')t (help|assist|translate|comply|provide)|I won'?t|Sorry, (but )?I can|抱歉|对不起，?我无法|我无法(协助|翻译|提供))"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// Seconds the server asked to wait (`Retry-After`).
    var retryAfter: Double?
    var retryAllowed = true
}

// MARK: - Languages

enum LanguageNames {
    /// English name of a language code, for prompts.
    static func english(_ code: String) -> String {
        switch code.lowercased() {
        case "zh", "zh-cn", "zh-hans": "Simplified Chinese"
        case "zh-tw", "zh-hant", "zh-hk": "Traditional Chinese"
        case "en": "English"
        case "ja": "Japanese"
        case "ko": "Korean"
        case "fr": "French"
        case "de": "German"
        case "es": "Spanish"
        case "it": "Italian"
        case "pt": "Portuguese"
        case "ru": "Russian"
        case "ar": "Arabic"
        default: Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
        }
    }
}

// MARK: - Large language model batches

/// The batch protocol shared by every large language model and agent: a JSON object of numbered texts in, the
/// same keys with translations out.
enum LLMBatch {
    static func systemPrompt(_ context: TranslationContext) -> String {
        let source = LanguageNames.english(context.sourceLanguage), target = LanguageNames.english(context.targetLanguage)
        var prompt = """
        You are an expert translator of academic papers. Translate each value of the JSON object the user sends from \(source) into \(target).

        Rules:
        - Reply with only a JSON object that has exactly the same keys, each mapped to its translation. No explanations, no code fences.
        - Placeholders like {v1}, {v2} stand for formulas. Keep every one of them exactly as written and put it where it belongs in the translated sentence.
        - {v0} is not a formula: it marks where the text breaks across a column or a page. Keep it once, at the corresponding point of your translation.
        - The values are consecutive passages of the paper, in reading order.
        - Keep citations ([12], [3, 7], Smith et al. (2020)), URLs, code, numbers and units unchanged.
        - Keep names of models, methods, datasets, metrics, software and abbreviations (e.g. ResNet-50, CLIP, mIoU, ImageNet, GAN) in their original form.
        - Use the established terminology of the field and translate terms consistently; follow the glossary.
        - Headings, table cells and other short items: translate concisely, without adding final punctuation.
        - Write fluent, natural \(target) academic prose. Do not add, omit or explain anything.
        - Translate every value in full, each under its own key: never merge two values, leave one out or give one back in \(source) (a value that is only a name, a number or a formula stays as it is).
        - Each value is one piece of text; keep it one piece (no line breaks).
        """
        if let title = context.title, !title.isEmpty { prompt += "\n\nPaper title: \(title)" }
        if let summary = context.summary, !summary.isEmpty { prompt += "\nAbstract: \(summary.prefix(1500))" }
        if !context.glossary.isEmpty {
            prompt += "\n\nGlossary (\(source) → \(target)):\n" + context.glossary.map { "- \($0.source) → \($0.target)" }.joined(separator: "\n")
        }
        if !context.figureCaptions.isEmpty {
            prompt += "\n\nThe figure labels to translate come from figures with these captions (for their meaning and terms; do not translate the captions):\n"
                + context.figureCaptions.map { "- \($0)" }.joined(separator: "\n")
        }
        return prompt
    }

    /// The user message: `{"1": "…", "2": "…"}` in reading order (sorted keys would read "1, 10, 11, …, 2"), with a note
    /// on which items are short.
    static func userMessage(_ items: [TranslationItem]) -> String {
        func json(_ string: String) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: string, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
        var message = "{" + items.enumerated().map { "\(json(String($0.offset + 1))): \(json($0.element.text))" }.joined(separator: ", ") + "}"
        let short = items.enumerated().filter { $0.element.isShort && $0.element.kind != .figure }.map { String($0.offset + 1) }
        if !short.isEmpty { message += "\n\nShort items (headings or table cells): " + short.joined(separator: ", ") }
        // Words read from the paper's pictures: labels to translate, each one, not names to keep.
        let labels = items.enumerated().filter { $0.element.kind == .figure }.map { String($0.offset + 1) }
        if !labels.isEmpty {
            message += "\n\nItems " + labels.joined(separator: ", ") + " are labels inside the paper's figures (diagram boxes, legends, axis titles), "
                + "read from the images in reading order. Translate every one of them completely, concisely and without final punctuation, "
                + "even single words such as Encoder, Prompt or Output, using the terms the paper itself uses; keep only proper names and "
                + "abbreviations (ResNet, SAM, GT) as they are. The labels were read by OCR and may have a misread letter: translate what "
                + "the label evidently says. A label that is unreadable noise: give it back unchanged."
        }
        return message
    }

    /// Reads the reply. Missing keys come back as nil.
    static func parse(_ reply: String, count: Int) -> [String?] {
        guard count > 0 else { return [] }
        let reply = withoutThinking(reply)
        if let object = jsonObject(in: reply) ?? lenientObject(in: reply) {
            let values = numbered(object, count: count)
            if values.contains(where: { $0 != nil }) { return values }
        }
        // A plain list of the translations, in order.
        if let list = jsonArray(in: reply), list.count == count { return list }
        return Array(repeating: nil, count: count)
    }

    /// The reply without what a reasoning model thought aloud before it (`<think>…</think>`): braces, quotes and
    /// drafts in there are not the answer.
    static func withoutThinking(_ reply: String) -> String {
        var text = reply.replacingOccurrences(of: #"(?s)<(think|thinking)>.*?</\1>"#, with: "", options: .regularExpression)
        // Only the closing tag (the opening one went with the prompt).
        for tag in ["</think>", "</thinking>"] {
            if let end = text.range(of: tag, options: .backwards) { text = String(text[end.upperBound...]) }
        }
        return text
    }

    /// The texts under "1", "2", …: at the top of `object`, or one level down (`{"translations": {…}}`, a list under
    /// one key). A text may itself be wrapped (`{"translation": "…"}`).
    static func numbered(_ object: [String: Any], count: Int) -> [String?] {
        func text(_ value: Any) -> String? {
            if let string = value as? String { return string }
            if let wrapped = value as? [String: Any] {
                let strings = wrapped.values.compactMap { $0 as? String }
                return strings.count == 1 ? strings[0] : (wrapped["translation"] ?? wrapped["text"] ?? wrapped["target"]) as? String
            }
            if let number = value as? NSNumber { return "\(number)" }
            return nil
        }
        var byNumber: [Int: String] = [:]
        for (key, value) in object {
            if let n = Int(key.trimmingCharacters(in: .whitespaces)), let string = text(value) { byNumber[n] = string }
        }
        if byNumber.isEmpty, object.count == 1, let inner = object.values.first {
            if let nested = inner as? [String: Any] { return numbered(nested, count: count) }
            if let list = inner as? [Any], list.count == count { return list.map(text) }
        }
        return (1...count).map { byNumber[$0] }
    }

    /// A JSON list of texts in `text`, if that is what it holds.
    static func jsonArray(in text: String) -> [String?]? {
        guard let start = text.firstIndex(of: "["), let end = text.lastIndex(of: "]"), start < end,
              let list = (try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8))) as? [Any],
              list.contains(where: { $0 is String }) else { return nil }
        return list.map { $0 as? String }
    }

    /// The first JSON object in `text` (models sometimes wrap it in code fences or add a sentence).
    static func jsonObject(in text: String) -> [String: Any]? {
        var candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let whole = (try? JSONSerialization.jsonObject(with: Data(candidate.utf8))) as? [String: Any] { return whole }
        if let fence = candidate.range(of: "```") {
            candidate = String(candidate[fence.upperBound...])
            if let newline = candidate.firstIndex(of: "\n") { candidate = String(candidate[candidate.index(after: newline)...]) }
            if let end = candidate.range(of: "```") { candidate = String(candidate[..<end.lowerBound]) }
        }
        // Reasoning models may print their thinking first.
        if let think = candidate.range(of: "</think>") { candidate = String(candidate[think.upperBound...]) }
        guard let start = candidate.firstIndex(of: "{"), let end = candidate.lastIndex(of: "}"), start < end else { return nil }
        let json = String(candidate[start...end])
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    /// `{"1": "…", "2": "…"}` whose values break JSON (a model writing "quotes" inside a translation): each value
    /// runs from its key to the last quote before the next key.
    static func lenientObject(in text: String) -> [String: Any]? {
        let pattern = try! NSRegularExpression(pattern: #""(\d+)"\s*:\s*""#)
        let ns = text as NSString
        let keys = pattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !keys.isEmpty else { return nil }
        var object: [String: Any] = [:]
        for (i, match) in keys.enumerated() {
            let start = match.range.location + match.range.length
            let limit = i + 1 < keys.count ? keys[i + 1].range.location : ns.length
            let chunk = ns.substring(with: NSRange(location: start, length: limit - start))
            guard let close = chunk.range(of: "\"", options: .backwards) else { continue }
            var value = String(chunk[..<close.lowerBound])
            value = value.replacingOccurrences(of: "\\n", with: " ").replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
            object[ns.substring(with: match.range(at: 1))] = value
        }
        return object.isEmpty ? nil : object
    }

    static func termsPrompt(_ context: TranslationContext) -> String {
        let target = LanguageNames.english(context.targetLanguage)
        return """
        You build glossaries for translating academic papers into \(target). From the excerpt the user sends, pick the technical terms whose translation must stay consistent (concepts, task names, phrases of the field), at most 30, and give the established \(target) translation of each.
        Leave out names of models, methods, datasets, metrics and software, and abbreviations, which stay untranslated.
        Reply with only JSON: {"terms": [{"source": "...", "target": "..."}]}
        """
    }

    static func parseTerms(_ reply: String) -> [GlossaryEntry] {
        guard let object = jsonObject(in: withoutThinking(reply)), let terms = object["terms"] as? [[String: Any]] else { return [] }
        return terms.compactMap { term in
            guard let source = term["source"] as? String, let target = term["target"] as? String,
                  !source.isEmpty, !target.isEmpty, source.count < 80 else { return nil }
            return GlossaryEntry(source: source, target: target)
        }
    }
}

// MARK: - HTTP

enum HTTP {
    /// One session for every service: its connections stay open between requests (HTTP/2 or keep-alive), so a token
    /// request, a warm-up and the translations after them all go over the same connection.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 180
        configuration.timeoutIntervalForResource = 600
        configuration.httpMaximumConnectionsPerHost = 16
        return URLSession(configuration: configuration)
    }()

    /// Hosts warmed lately, and when: one warm-up per host every `warmInterval` seconds is enough to keep it open.
    nonisolated(unsafe) private static var warmedAt: [String: Date] = [:]
    private static let warmLock = NSLock()
    static let warmInterval: TimeInterval = 30

    /// True the first time in `warmInterval` for `host` (and notes the time).
    static func shouldWarm(_ host: String) -> Bool {
        warmLock.withLock {
            if let last = warmedAt[host], Date().timeIntervalSince(last) < warmInterval { return false }
            warmedAt[host] = Date()
            return true
        }
    }

    /// Opens a connection to `url`'s host with a body-less request (HEAD) and leaves it in the session's pool for the
    /// translation that follows. The answer does not matter; no text is sent.
    static func warm(_ url: URL) async {
        guard let name = url.host() else { return }
        let host = url.port.map { "\(name):\($0)" } ?? name
        guard shouldWarm(host) else { return }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "HEAD"
        if (try? await session.data(for: request)) == nil {
            // Unreachable for now: the next warm-up may try again at once.
            warmLock.withLock { warmedAt[host] = nil }
        }
    }

    /// With its port: on one machine that is what tells services apart.
    private static func host(of request: URLRequest) -> String? {
        request.url.flatMap { url -> String? in
            guard let name = url.host() else { return nil }
            return url.port.map { "\(name):\($0)" } ?? name
        }
    }

    /// What a non-2xx answer becomes.
    private static func failure(_ http: HTTPURLResponse, body data: Data, host: String?) -> ProviderError {
        let body = String(decoding: data.prefix(2000), as: UTF8.self)
        let refused = [400, 403, 422, 451].contains(http.statusCode) && ProviderError.isContentRefusal(body)
        var error = ProviderError(kind: refused ? .refused : .http(http.statusCode), detail: "Error code: \(http.statusCode) - \(body)", host: host)
        if let retry = http.value(forHTTPHeaderField: "Retry-After"), let seconds = Double(retry) { error.retryAfter = seconds }
        return error
    }

    /// What a failure of the transport becomes.
    private static func failure(_ error: Error, host: String?) -> ProviderError {
        if let error = error as? ProviderError { return error }
        if error is CancellationError { return ProviderError(kind: .cancelled, detail: "cancelled", host: host) }
        if let error = error as? URLError {
            if error.code == .cancelled { return ProviderError(kind: .cancelled, detail: "cancelled", host: host) }
            return ProviderError(kind: .network, detail: networkDetail(error), host: host)
        }
        return ProviderError(kind: .network, detail: "Connection error: \(error.localizedDescription)", host: host)
    }

    /// Sends `request`; non-2xx answers and transport failures become `ProviderError`s.
    static func send(_ request: URLRequest) async throws -> Data {
        let host = host(of: request)
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError(kind: .invalidResponse, detail: "no HTTP response", host: host)
            }
            guard (200..<300).contains(http.statusCode) else { throw failure(http, body: data, host: host) }
            return data
        } catch {
            throw failure(error, host: host)
        }
    }

    /// Sends `request` and hands over its answer as it arrives: each event of a stream (server-sent events: the text
    /// after `data:`) goes to `event`, and nil comes back at its end. A server that answers in one piece instead
    /// (JSON: it does not stream, whatever was asked) gets its whole body returned.
    ///
    /// A reply that takes minutes to write no longer runs into the time limit of a request, which now only counts the
    /// silence between two pieces; and how far the reply has come is known, not guessed.
    static func stream(_ request: URLRequest, event: (String) throws -> Void) async throws -> Data? {
        let host = host(of: request)
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError(kind: .invalidResponse, detail: "no HTTP response", host: host)
            }
            guard (200..<300).contains(http.statusCode) else {
                var body = Data()
                for try await byte in bytes where body.count < 4000 { body.append(byte) }
                throw failure(http, body: body, host: host)
            }
            // Lines end at a line feed only: a text may hold other characters Unicode calls line ends (U+2028).
            var whole = Data(), line = Data()
            var isStream: Bool? = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().contains("event-stream") ? true : nil
            func take(_ line: Data) throws -> Bool {
                var text = String(decoding: line, as: UTF8.self)
                if text.hasSuffix("\r") { text.removeLast() }
                if isStream == nil, !text.trimmingCharacters(in: .whitespaces).isEmpty {
                    isStream = text.hasPrefix("data:") || text.hasPrefix("event:") || text.hasPrefix(":")
                }
                guard isStream == true, text.hasPrefix("data:") else { return true }
                let payload = text.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { return false }
                if !payload.isEmpty { try event(payload) }
                return true
            }
            for try await byte in bytes {
                if isStream != true { whole.append(byte) }
                if byte == 0x0A {
                    let goesOn = try take(line)
                    line.removeAll(keepingCapacity: true)
                    if !goesOn { return nil }
                } else {
                    line.append(byte)
                }
            }
            if !line.isEmpty { _ = try take(line) }
            return isStream == true ? nil : whole
        } catch {
            throw failure(error, host: host)
        }
    }

    /// URLError in the words the classifier knows.
    static func networkDetail(_ error: URLError) -> String {
        let host = error.failingURL?.host() ?? ""
        switch error.code {
        case .cannotFindHost, .dnsLookupFailed: return "nodename nor servname provided, or not known: \(host)"
        case .cannotConnectToHost: return "Connection refused: \(host)"
        case .timedOut: return "Connection timed out: \(host)"
        case .networkConnectionLost: return "Connection reset: server disconnected: \(host)"
        case .notConnectedToInternet: return "Network is unreachable"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid:
            return "SSLError: \(host)"
        default: return "Connection error: \(error.localizedDescription) \(host)"
        }
    }

    static func json(_ data: Data) throws -> Any {
        do { return try JSONSerialization.jsonObject(with: data) } catch {
            throw ProviderError(kind: .invalidResponse, detail: "unreadable reply: " + String(decoding: data.prefix(300), as: UTF8.self))
        }
    }

    static func request(_ url: URL, method: String = "POST", headers: [String: String] = [:], json body: Any? = nil,
                        timeout: TimeInterval = 180) throws -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }
}

// MARK: - Replies as they arrive

/// How far the reply to the request under way has come: the characters of the answer received so far (0: the model is
/// still thinking, but alive). Whoever asked sets `sink` around the call; providers that read their reply as it
/// arrives report to it.
enum StreamProgress {
    @TaskLocal static var sink: (@Sendable (Int) -> Void)?

    static func report(_ characters: Int) { sink?(characters) }
}

// MARK: - Parameters a server may not take

/// Parameters Folio adds to a request on its own (a low temperature, a thinking level kept low) are not known to every
/// model and server behind an API: a 400 that turns one down must not stop the translation. The request goes again
/// without it, and what was turned down is remembered while the app runs, so later requests leave it out at once.
/// Parameters the user chose are never dropped this way; their refusal is shown.
final class ParameterMemory: @unchecked Sendable {
    static let shared = ParameterMemory()
    private let lock = NSLock()
    private var refused: [String: Set<String>] = [:]

    func refused(for key: String) -> Set<String> { lock.withLock { refused[key] ?? [] } }
    func add(_ names: [String], for key: String) { lock.withLock { refused[key, default: []].formUnion(names) } }

    /// The parameter among `sent` that a server's answer (`detail` of an HTTP 400 or 422) names as the one it does
    /// not take; nil when it names none of them.
    static func rejected(in detail: String, among sent: [String]) -> String? {
        let text = detail.lowercased()
        guard text.range(of: #"unsupported|not support|unknown|unrecognized|unexpected|invalid|not allowed|not permitted|extra|does not exist|only the default|deprecated|incompatible|cannot be"#,
                         options: .regularExpression) != nil else { return nil }
        return sent.sorted { $0.count > $1.count }.first { text.contains($0.lowercased()) }
    }

    /// Sends a request with the optional parameters `extras` (by name), as `send` builds it from those left. On a 400
    /// or 422 the one the server names goes (or, when it names none, all of them) and the request is sent again;
    /// what worked without them is remembered under `key`. A request that fails without them as well fails with
    /// its first answer: the parameters were not the reason.
    static func send(key: String, extras: [String: Any], _ send: ([String: Any]) async throws -> Data) async throws -> Data {
        var extras = extras
        for name in shared.refused(for: key) { extras[name] = nil }
        var first: ProviderError?
        var dropped: [String] = []
        while true {
            do {
                let data = try await send(extras)
                if !dropped.isEmpty { shared.add(dropped, for: key) }
                return data
            } catch let error as ProviderError {
                guard case .http(let status) = error.kind, status == 400 || status == 422, !extras.isEmpty else { throw first ?? error }
                first = first ?? error
                let names = rejected(in: error.detail, among: Array(extras.keys)).map { [$0] } ?? Array(extras.keys)
                for name in names { extras[name] = nil }
                dropped += names
            }
        }
    }
}

// MARK: - Placeholders

enum Placeholders {
    /// `{v1}` as written, or as a translator mangled it (`{ v1 }`, `｛v1｝`, `{V1}`).
    static let pattern = try! NSRegularExpression(pattern: #"[{｛]\s*[vV]\s*(\d+)\s*[}｝]"#)

    /// Rewrites each placeholder with `transform(n)`.
    static func replace(in text: String, _ transform: (Int) -> String) -> String {
        let ns = text as NSString
        var result = ""
        var cursor = 0
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            result += transform(Int(ns.substring(with: match.range(at: 1))) ?? 0)
            cursor = match.range.location + match.range.length
        }
        return result + ns.substring(from: cursor)
    }

    static func numbers(in text: String) -> [Int] {
        let ns = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { Int(ns.substring(with: $0.range(at: 1))) }
    }
}
