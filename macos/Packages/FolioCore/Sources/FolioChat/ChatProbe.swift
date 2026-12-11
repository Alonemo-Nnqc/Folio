import Foundation
import FolioTranslate

/// What an agent offers — its models, each with the thinking levels the agent states for it — read by starting it
/// once in a scratch folder (CHAT-03), so the picker can show them for agents the chat is not using yet. Only agents
/// that list their models without opening a session are probed (Codex, Claude Code, pi): others would leave an empty
/// session in their own history, and show what they offer once a chat starts them.
public enum ChatProbe {
    public static let probed: Set<LocalAgent> = [.codex, .claude, .pi]

    public static func options(for agent: LocalAgent, environment: ChatEnvironment) async -> [ChatConfigOption]? {
        guard probed.contains(agent), let executable = agent.locate(customPath: environment.customPaths[agent]) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: "folio-probe-\(agent.rawValue)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var setup = ChatSetup(agent: agent, executable: executable, workingDirectory: folder, access: .readOnly)
        setup.probing = true
        guard let driver = try? await ChatDrivers.make(setup) else { return nil }
        let reported = Task { () -> [ChatConfigOption]? in
            for await event in driver.events {
                if case .configOptions(let options) = event, options.contains(where: { $0.category == .model }) { return options }
            }
            return nil
        }
        let result = await withTaskGroup(of: [ChatConfigOption]?.self) { group in
            group.addTask {
                do { try await driver.start() } catch { return nil }
                return await reported.value
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(20))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        reported.cancel()
        await driver.close()
        return result
    }
}
