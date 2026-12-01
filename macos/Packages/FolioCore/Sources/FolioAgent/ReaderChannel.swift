import Foundation

/// How folio-cli reaches the running app's reader (CHAT-12): a local HTTP channel on 127.0.0.1 with a random port
/// and a token, both chosen when Folio starts and written to `reader-channel.json` (readable by the user only). A
/// reading chat also passes them in the environment, with the chat's id so the right reader window answers.
public enum ReaderChannel {
    public static let tokenHeader = "x-folio-reader-token"
    public static let portVariable = "FOLIO_READER_PORT"
    public static let tokenVariable = "FOLIO_READER_TOKEN"
    public static let chatVariable = "FOLIO_CHAT_SESSION"

    public struct Endpoint: Sendable, Hashable, Codable {
        public var port: UInt16
        public var token: String

        public init(port: UInt16, token: String) {
            self.port = port
            self.token = token
        }
    }

    /// ~/Library/Application Support/Folio/reader-channel.json
    public static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Folio/reader-channel.json")
    }

    /// Written by the app when the channel opens; removed when Folio quits.
    public static func publish(_ endpoint: Endpoint) throws {
        let url = file
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(endpoint)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func withdraw() {
        try? FileManager.default.removeItem(at: file)
    }

    /// The running app's channel: from the chat's environment, else from the file.
    public static func current(environment: [String: String] = ProcessInfo.processInfo.environment) -> Endpoint? {
        if let port = environment[portVariable].flatMap(UInt16.init), let token = environment[tokenVariable], !token.isEmpty {
            return Endpoint(port: port, token: token)
        }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Endpoint.self, from: data)
    }

    /// Calls the reader. `path`: state, goto, highlight.
    static func call(_ path: String, _ body: JSONValue, environment: [String: String] = ProcessInfo.processInfo.environment) async throws -> JSONValue {
        guard let endpoint = current(environment: environment) else {
            throw ToolError("Folio is not running, so its reader cannot be reached. Open Folio and the paper first.")
        }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(endpoint.port)/reader/\(path)")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue(endpoint.token, forHTTPHeaderField: tokenHeader)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload = body
        if case .object(var object) = payload, let chat = environment[chatVariable] {
            object["chat"] = .string(chat)
            payload = .object(object)
        }
        request.httpBody = Data(payload.encoded().utf8)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw ToolError("Folio's reader did not answer (is Folio running?): \(error.localizedDescription)")
        }
        let value = (try? JSONValue.decode(data)) ?? .null
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ToolError(value["error"]?.stringValue ?? "Folio's reader refused the request.")
        }
        return value
    }
}
