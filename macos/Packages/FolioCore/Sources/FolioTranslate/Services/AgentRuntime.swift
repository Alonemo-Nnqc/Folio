import Foundation

/// What the reading chat (FolioChat) shares with translating through a local agent: the environment the agent runs
/// in, and how its error messages are read.
public enum AgentRuntime {
    /// The login shell's environment with the user's PATH, HOME and proxy settings, without the variables of an agent
    /// session Folio may have been started from.
    public static func environment() -> [String: String] { LocalProcess.environment() }

    /// What an agent's error message means for the user.
    public enum Problem: Sendable, Equatable {
        /// The user has to do something first: sign in, choose a model or provider, update the agent.
        case needsSetup
        case rateLimited
        case outOfCredits
        case modelUnavailable
        case refused
        case other
    }

    /// The problem an error text describes, and the one line of it worth showing.
    public static func diagnose(_ text: String, agent: LocalAgent) -> (problem: Problem, message: String) {
        let error = AgentFailure.classify(text, agent: agent)
        let message = AgentFailure.firstMeaningfulLine(AgentFailure.stripANSI(text))
        let problem: Problem = switch error.kind {
        case .agentSetup: .needsSetup
        case .http(429): .rateLimited
        case .http(402): .outOfCredits
        case .http(404) where error.detail.hasSuffix("model_not_found"): .modelUnavailable
        case .refused: .refused
        default: .other
        }
        return (problem, message)
    }

    public static func stripANSI(_ text: String) -> String { AgentFailure.stripANSI(text) }
}
