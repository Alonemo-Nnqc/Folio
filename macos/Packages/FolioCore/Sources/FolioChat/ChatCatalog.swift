import Foundation
import FolioTranslate

/// Which protocol a driver speaks.
public enum ChatDriverKind: String, Sendable, Codable {
    /// Agent Client Protocol over stdio.
    case acp
    /// `codex app-server` (JSON-RPC).
    case codex
    /// `claude -p` with stream-json in both directions.
    case claude
    /// agy's own stream-json (`event` records).
    case agy
    /// `pi --mode rpc`.
    case pi
    /// One process per message; the conversation is replayed as text.
    case oneShot
}

/// How Folio runs each agent for the chat (doc/开发计划-1.7-阅读对话.md §二, checked against the real commands
/// on 2026-12-01 where installed, against the ACP registry otherwise).
public struct ChatCatalogEntry: Sendable {
    public var agent: LocalAgent
    public var driver: ChatDriverKind
    /// Opens the agent's own interface in Terminal so the user can sign in.
    public var loginCommand: [String]?
    /// Arguments that start the protocol for `setup`.
    let arguments: @Sendable (ChatSetup) -> [String]
    /// Continues a session in the agent's own interface (更多 ▸ 在终端中继续).
    let continueArguments: (@Sendable (_ sessionID: String, _ workingDirectory: URL) -> [String])?
    /// The thinking level is given when the agent starts; changing it means resuming the session.
    public var effortAtLaunch: Bool

    /// Whether it was seen to read AGENTS.md (CLAUDE.md …) in its working folder when Folio starts it
    /// (`-FolioSharedSelfTest`). The others get the instructions with a session's first message: Grok does not read them
    /// over its protocol, and would know nothing of the user's rules, memory and skills.
    public var readsInstructions: Bool { [.claude, .codex, .pi, .antigravity, .deepseek, .codebuddy].contains(agent) }

    /// Variables the agent needs for `setup` (dsh's read-only sandbox).
    public func launchEnvironment(for setup: ChatSetup) -> [String: String] {
        guard !setup.viaAdapter, setup.access == .readOnly else { return [:] }
        // dsh's headless profile never asks: its own sandbox, read-only, is what keeps the folder unchanged.
        return agent == .deepseek ? ["DSH_PERMISSION_MODE": "read-only"] : [:]
    }

    public func launchArguments(for setup: ChatSetup) -> [String] {
        setup.viaAdapter ? setup.extraArguments : arguments(setup) + setup.extraArguments
    }

    /// The command (after the executable) that continues `sessionID` in Terminal; nil when the agent cannot.
    public func continueCommand(sessionID: String, workingDirectory: URL) -> [String]? {
        continueArguments?(sessionID, workingDirectory)
    }
}

public enum ChatCatalog {
    /// DeepSeek Harness's models (its deepseek-official provider) and their thinking levels: the four the DeepSeek
    /// API takes (off, low, high, max), as dsh offers them.
    public static let deepseekModels: [(model: String, levels: [String])] = [
        ("deepseek-v4-flash", ["off", "low", "high", "max"]),
        ("deepseek-v4-pro", ["off", "low", "high", "max"]),
    ]

    /// dsh takes its model and level from its profile: a patch layer (`--patch`) replaces the default-model entry.
    static func deepseekPatch(_ setup: ChatSetup) -> [String] {
        let model = setup.model?.trimmingCharacters(in: .whitespaces) ?? ""
        let effort = setup.effort?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !model.isEmpty || !effort.isEmpty, !setup.viaAdapter else { return [] }
        var yaml = "- id: agent-default-model\n  config:\n    provider: deepseek-official\n    model: \(model.isEmpty ? "deepseek-v4-flash" : model)\n"
        if !effort.isEmpty { yaml += "    reasoningEffort: \(effort)\n" }
        let file = setup.workingDirectory.appending(path: ".folio-dsh-model.yml")
        guard (try? yaml.write(to: file, atomically: true, encoding: .utf8)) != nil else { return [] }
        return ["--patch", file.path]
    }

    /// `[flag, value]`, or nothing when there is no value.
    static func option(_ flag: String, _ value: String?) -> [String] {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return [] }
        return [flag, value]
    }

    public static func entry(for agent: LocalAgent) -> ChatCatalogEntry {
        let command = agent.command
        func acp(_ base: [String], login: [String]? = [command], model: String? = nil, effort: String? = nil, ask: [String] = [],
                 resume: String? = nil, before: Bool = false) -> ChatCatalogEntry {
            let arguments: @Sendable (ChatSetup) -> [String] = { setup in
                var options: [String] = []
                if setup.access == .readOnly { options += ask }
                if let model { options += ChatCatalog.option(model, setup.model) }
                if let effort { options += ChatCatalog.option(effort, setup.effort) }
                return before ? options + base : base + options
            }
            var continuing: (@Sendable (String, URL) -> [String])?
            if let resume {
                continuing = { id, _ in [command, resume, id] }
            }
            return ChatCatalogEntry(agent: agent, driver: .acp, loginCommand: login, arguments: arguments,
                                    continueArguments: continuing, effortAtLaunch: effort != nil)
        }
        switch agent {
        case .claude:
            return ChatCatalogEntry(agent: agent, driver: .claude, loginCommand: ["claude"], arguments: { setup in
                var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                                 "--include-partial-messages", "--permission-prompt-tool", "stdio"]
                if setup.access == .readOnly { arguments += ["--permission-mode", "default"] }
                arguments += ChatCatalog.option("--model", setup.model) + ChatCatalog.option("--effort", setup.effort) + ChatCatalog.option("--resume", setup.resumeID)
                if !setup.mcpServers.isEmpty { arguments += ["--mcp-config", ClaudeStreamDriver.mcpConfig(setup.mcpServers)] }
                return arguments + ClaudeMemory.arguments(chat: setup.workingDirectory)
            }, continueArguments: { id, folder in ["claude", "--resume", id] + ClaudeMemory.arguments(chat: folder) }, effortAtLaunch: true)
        case .codex:
            return ChatCatalogEntry(agent: agent, driver: .codex, loginCommand: ["codex", "login"],
                                    arguments: { _ in ["app-server"] },
                                    continueArguments: { id, _ in ["codex", "resume", id] }, effortAtLaunch: false)
        case .antigravity:
            return ChatCatalogEntry(agent: agent, driver: .agy, loginCommand: ["agy"], arguments: { setup in
                var arguments: [String] = []
                // print mode has no permission callback: plan mode reads and answers without changing the folder.
                if setup.access == .readOnly { arguments += ["--mode", "plan"] }
                arguments += ChatCatalog.option("--model", setup.model)
                if LocalAgent.effort(inModelName: setup.model) == nil, setup.model?.isEmpty ?? true { arguments += ChatCatalog.option("--effort", setup.effort) }
                arguments += ChatCatalog.option("--conversation", setup.resumeID)
                return arguments + ["--input-format", "stream-json", "--output-format", "stream-json", "-p="]
            }, continueArguments: { id, _ in ["agy", "--conversation", id] }, effortAtLaunch: true)
        case .pi:
            return ChatCatalogEntry(agent: agent, driver: .pi, loginCommand: ["pi"], arguments: { setup in
                var arguments = ["--mode", "rpc", "--session-dir", PiRPCDriver.sessionFolder(setup.workingDirectory).path]
                // pi never asks before a tool runs: read-only means only its reading tools are there.
                if setup.access == .readOnly { arguments += ["--tools", "read,grep,find,ls"] }
                arguments += ChatCatalog.option("--model", setup.model) + ChatCatalog.option("--thinking", setup.effort) + ChatCatalog.option("--session", setup.resumeID)
                return arguments
            }, continueArguments: { id, folder in ["pi", "--session-dir", PiRPCDriver.sessionFolder(folder).path, "--session", id] },
            effortAtLaunch: false)
        case .deepseek:
            return ChatCatalogEntry(agent: agent, driver: .oneShot, loginCommand: ["dsh", "--profile", "tui"],
                                    arguments: { setup in ["--profile", "headless"] + ChatCatalog.deepseekPatch(setup) },
                                    continueArguments: nil, effortAtLaunch: true)
        case .amp:
            // Without the ACP adapter (设置 ▸ AI ▸ 对话 ▸ 下载组件), one `amp -x` per message.
            return ChatCatalogEntry(agent: agent, driver: .oneShot, loginCommand: ["amp", "login"],
                                    arguments: { _ in ["-x"] }, continueArguments: nil, effortAtLaunch: true)
        case .gemini:
            return acp(["--acp"], model: "-m", resume: "--resume")
        case .grok:
            // Options belong before `agent`; the user's always-approve setting is overridden so writes ask first.
            return acp(["agent", "stdio"], login: ["grok", "login"], model: "-m", effort: "--reasoning-effort",
                       ask: ["--permission-mode", "default"], resume: "--resume", before: true)
        case .codebuddy:
            return acp(["--acp"], model: "--model", effort: "--effort", ask: ["--permission-mode", "default"], resume: "--resume")
        case .hermes:
            return acp(["acp"], login: ["hermes", "setup"], resume: "--resume")
        case .openclaw:
            return acp(["acp"], login: ["openclaw", "gateway"])
        case .copilot:
            return acp(["--acp"], model: "--model", resume: "--resume")
        case .cursor:
            return acp(["acp"], login: [command, "login"], resume: "--resume")
        case .qwen:
            return acp(["--acp"], model: "-m", resume: "--resume")
        case .opencode:
            return acp(["acp"], login: ["opencode", "auth", "login"])
        case .kiro:
            return acp(["acp"], login: ["kiro-cli", "login"])
        case .cline:
            return acp(["--acp"])
        case .kimi:
            return acp(["acp"])
        case .droid:
            return acp(["exec", "--output-format", "acp-daemon"])
        case .goose:
            return acp(["acp"], login: ["goose", "configure"])
        }
    }
}
