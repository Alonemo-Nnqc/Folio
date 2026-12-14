import Foundation

/// A queue for actual Codex subprocesses, not just batches. Every paper, glossary, figure and repair
/// uses this gate. A 429 pauses new launches across translation jobs before the slot is handed back.
final class CodexProcessGate: Sendable {
    static let maxConcurrent = 2
    static let shared = CodexProcessGate(maxConcurrent)
    private let slots: AsyncSemaphore
    private let cooldown = RateGate()

    init(_ concurrency: Int) { slots = AsyncSemaphore(concurrency) }

    func run(_ body: @Sendable () async throws -> String) async throws -> String {
        try await slots.wait()
        defer { slots.signal() }
        try await cooldown.wait()
        try Task.checkCancellation()
        do {
            return try await body()
        } catch var error as ProviderError where error.kind == .http(429) {
            let seconds = CodexTranslation.cooldown(error.retryAfter)
            await cooldown.pause(for: seconds)
            error.retryAfter = seconds
            throw error
        }
    }
}

enum CodexTranslation {
    static let timeout: TimeInterval = 180
    static let attempts = 3

    static func cooldown(_ hint: Double?) -> Double { min(60, max(2, hint ?? 8)) }

    static func retryAfter(_ text: String) -> Double? {
        if let seconds = text.firstMatch(of: /(?i)retry[-_ ]after["\s:=]+(\d+(?:\.\d+)?)(?=[\s",;)]|$)/)?.output.1 {
            return Double(seconds)
        }
        if let match = text.firstMatch(of: /(?i)try again in\s+(\d+(?:\.\d+)?)\s*(ms|s(?:ec(?:onds?)?)?)\b/) {
            return Double(match.output.1).map { match.output.2.lowercased() == "ms" ? $0 / 1000 : $0 }
        }
        return nil
    }

    /// `--json` output is a stream of events, not the answer. A reconnect message can be followed by a
    /// successful turn, but a terminal failure must not be mistaken for a reply (or for the echoed prompt).
    static func reply(status: Int32, stdout: String, stderr: String, outputFile: URL) throws -> String {
        var terminal: String?, incidental: String?
        for line in stdout.split(whereSeparator: \.isNewline).reversed() {
            guard line.contains("\"turn.failed\"") || (incidental == nil && line.contains("\"error\"")),
                  let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if event["type"] as? String == "turn.failed" {
                terminal = (event["error"] as? [String: Any])?["message"] as? String ?? "Codex turn failed"
                break
            }
            if event["type"] as? String == "error", incidental == nil { incidental = event["message"] as? String }
        }
        if status == 0, terminal == nil, let answer = try? String(contentsOf: outputFile, encoding: .utf8),
           !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return answer }
        let message = terminal ?? incidental ?? markedError(stderr + "\n" + stdout)
            ?? stderr.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? "Codex exited without a final reply (exit \(status))"
        throw AgentFailure.classify(message, agent: .codex)
    }

    static func markedError(_ text: String) -> String? {
        AgentFailure.stripANSI(text).split(whereSeparator: \.isNewline).reversed()
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.uppercased().hasPrefix("ERROR:") && !$0.lowercased().hasPrefix("error: reconnecting") }
    }
}
