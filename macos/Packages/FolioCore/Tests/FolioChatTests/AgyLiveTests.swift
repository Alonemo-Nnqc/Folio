import Foundation
import Testing
@testable import FolioTranslate
@testable import FolioChat

/// With the agy on this Mac and its own login: `FOLIO_LIVE_AGY=1 swift test --filter AgyLive`. A chat, the model list and a
/// translation at the same time, all in one process that leaves by itself.
@Suite struct AgyLiveTests {
    private static func processes() -> Int {
        let ps = Process(), out = Pipe()
        ps.executableURL = URL(filePath: "/bin/ps")
        ps.arguments = ["-axo", "command"]
        ps.standardOutput = out
        try? ps.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.split(separator: "\n").filter { $0.contains("agy acp --dangerously") }.count
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FOLIO_LIVE_AGY"] != nil)) func oneProcessForEverything() async throws {
        let agy = try #require(LocalAgent.antigravity.locate())
        let folder = FileManager.default.temporaryDirectory.appending(path: "folio-agy-live-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let most = Counter()
        let watch = Task.detached { while !Task.isCancelled { most.note(Self.processes()); try? await Task.sleep(for: .milliseconds(150)) } }

        async let models = AgentModels.models(for: .antigravity, executable: agy)
        async let translated: [String] = withThrowingTaskGroup(of: String.self) { group in
            for word in ["apple", "river", "window", "domain shift", "gradient", "attention"] {
                group.addTask { try await AgentProvider(agent: .antigravity, executable: agy).complete(system: "Translate the values to Simplified Chinese. Reply with the JSON object only.", user: "{\"1\": \"\(word)\"}") }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        var setup = ChatSetup(agent: .antigravity, executable: agy, workingDirectory: folder, effort: "low")
        let driver = try await ChatDrivers.make(setup)
        #expect(driver is ACPDriver)
        let log = EventLog(driver.events)
        try await driver.start()
        _ = try await driver.prompt([.text("Remember the word heliotrope. Reply with: ok")])
        print("models", try await models.prefix(12), "translated", try await translated)
        print("options", log.options.map { "\($0.category) \($0.current ?? "-")" }, "said", log.text)
        #expect(try await translated.count == 6)
        #expect(await !models.isEmpty)
        let session = try #require(log.sessionIDs.first)
        await driver.close()

        // Continued later, with a model named as the list names it.
        setup.resumeID = session
        setup.model = await models.first { $0.hasSuffix("-low") }
        let again = try await ChatDrivers.make(setup)
        let second = EventLog(again.events)
        try await again.start()
        _ = try await again.prompt([.text("Which word did I ask you to remember? One word.")])
        print("model", setup.model ?? "-", "options", second.options.map { "\($0.category) \($0.current ?? "-")" }, "said", second.text)
        #expect(second.text.lowercased().contains("heliotrope"))
        await again.close()
        watch.cancel()
        print("most agy processes at once:", most.value)
        #expect(most.value == 1)
        try? FileManager.default.removeItem(at: folder)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var most = 0
        func note(_ n: Int) { lock.withLock { most = max(most, n) } }
        var value: Int { lock.withLock { most } }
    }
}
