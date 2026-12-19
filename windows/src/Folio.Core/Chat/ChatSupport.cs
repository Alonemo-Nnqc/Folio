using System.Collections.Concurrent;
using System.Text.Json.Nodes;
using Folio.Core.Agent;
using Folio.Core.Translate.Services;

namespace Folio.Core.Chat;

// Port of macos/.../FolioChat/ChatDriver.swift (gate, failures, tool input) and ChatCatalog.swift.

/// <summary>One conversation with one agent process, in the agent's own protocol.</summary>
public interface IChatDriver
{
    event Action<ChatEvent>? Events;
    Task Start();
    Task<StopReason> Prompt(IReadOnlyList<PromptBlock> blocks);
    Task Cancel();
    Task Answer(string permissionId, PermissionAnswer answer);
    /// <summary>False: this agent takes it only when it starts, so the session is resumed with the new value.</summary>
    Task<bool> SetOption(string id, string value);
    /// <summary>The session's name in the agent's own history. False: this agent has none, or did not take it.</summary>
    Task<bool> SetTitle(string title) => Task.FromResult(false);
    Task Close();
}

/// <summary>Decides, for each thing the agent asks to do, whether it runs or waits for the user's card (CHAT-07).</summary>
public sealed class PermissionGate(ChatAccess access, Action<ChatEvent> send)
{
    readonly ConcurrentDictionary<string, TaskCompletionSource<PermissionAnswer>> _waiting = new();
    readonly HashSet<ToolKind> _allowed = [];

    public async Task<PermissionAnswer> Decide(PermissionRequest request)
    {
        var kind = request.Call.Kind;
        if (access == ChatAccess.Full) return PermissionAnswer.AllowOnce;
        if (access == ChatAccess.ReadOnly && kind.OnlyReads()) return PermissionAnswer.AllowOnce;
        lock (_allowed) if (_allowed.Contains(kind)) return PermissionAnswer.AllowOnce;
        var waiting = new TaskCompletionSource<PermissionAnswer>(TaskCreationOptions.RunContinuationsAsynchronously);
        _waiting[request.Id] = waiting;
        send(new ChatEvent.Permission(request));
        var answer = await waiting.Task;
        if (answer == PermissionAnswer.AllowForChat) lock (_allowed) _allowed.Add(kind);
        return answer;
    }

    public void Answer(string id, PermissionAnswer answer)
    {
        if (_waiting.TryRemove(id, out var waiting)) waiting.TrySetResult(answer);
    }

    public void CancelAll()
    {
        foreach (var id in _waiting.Keys.ToList()) Answer(id, PermissionAnswer.Cancelled);
    }

    public static PermissionOption? Matching(PermissionAnswer answer, IReadOnlyList<PermissionOption> options) => answer switch
    {
        PermissionAnswer.AllowOnce => options.FirstOrDefault(o => o.Kind == PermissionKind.AllowOnce) ?? options.FirstOrDefault(o => o.Kind == PermissionKind.AllowAlways),
        PermissionAnswer.AllowForChat => options.FirstOrDefault(o => o.Kind == PermissionKind.AllowAlways) ?? options.FirstOrDefault(o => o.Kind == PermissionKind.AllowOnce),
        PermissionAnswer.Reject => options.FirstOrDefault(o => o.Kind == PermissionKind.RejectOnce) ?? options.FirstOrDefault(o => o.Kind == PermissionKind.RejectAlways),
        _ => null,
    };
}

public static class ChatFailures
{
    /// <summary>A failure from an agent's error text: what it means, and how the user can fix it.</summary>
    public static ChatFailure From(string text, LocalAgent agent, IReadOnlyList<string>? login = null)
    {
        var error = AgentFailure.Classify(text, agent);
        var message = AgentFailure.FirstMeaningfulLine(AgentFailure.StripAnsi(text));
        if (string.IsNullOrWhiteSpace(message)) message = Loc.S("智能体没有说明原因");
        return error.Kind switch
        {
            ProviderError.Kinds.AgentSetup => new ChatFailure(FailureKind.NeedsSetup, message,
                (login ?? ChatCatalog.Entry(agent).LoginCommand) is { } command ? new FailureAction("terminal", command, Loc.S("在终端中登录")) : null),
            ProviderError.Kinds.Http when error.Status == 429 => new ChatFailure(FailureKind.RateLimited, message, new FailureAction("retry")),
            ProviderError.Kinds.Http when error.Status == 402 => new ChatFailure(FailureKind.OutOfCredits, message),
            ProviderError.Kinds.Http when error.Status == 404 && error.Detail.EndsWith("model_not_found") => new ChatFailure(FailureKind.ModelUnavailable, message),
            ProviderError.Kinds.Refused => new ChatFailure(FailureKind.Refused, message),
            _ => new ChatFailure(FailureKind.Other, message, new FailureAction("retry")),
        };
    }

    public static ChatFailure Ended(string diagnostics, LocalAgent agent)
    {
        var text = diagnostics.Trim();
        if (text.Length == 0) return new ChatFailure(FailureKind.Crashed, Loc.S("智能体意外退出"), new FailureAction("retry"));
        var failure = From(text, agent);
        if (failure.Kind == FailureKind.Other) failure.Kind = FailureKind.Crashed;
        return failure;
    }
}

public static class ToolInput
{
    static readonly string[] Keys = ["command", "cmd", "file_path", "path", "target_file", "Path", "AbsolutePath", "query", "pattern", "url", "Url", "target_directory"];

    /// <summary>A short, readable form of a tool's input: the command, the path, the query; else compact JSON.</summary>
    public static string? Summary(JsonNode? value)
    {
        if (value == null) return null;
        if (value.Str() is { } text) return text;
        foreach (var key in Keys)
        {
            var field = value.At(key);
            if (field.Str() is { Length: > 0 } s) return s;
            if (field is JsonArray parts) return string.Join(' ', parts.Select(p => p.Str()));
        }
        var json = Json.Encode(value);
        return json == "{}" ? null : json[..Math.Min(600, json.Length)];
    }
}

public enum DriverKind { Acp, Codex, Claude, Agy, Pi, OneShot }

/// <summary>How Folio runs each agent for the chat (doc/开发计划-1.7-阅读对话.md §二).</summary>
public sealed class CatalogEntry
{
    public required LocalAgent Agent { get; init; }
    public required DriverKind Driver { get; init; }
    public IReadOnlyList<string>? LoginCommand { get; init; }
    public required Func<ChatSetup, List<string>> Arguments { get; init; }
    public Func<string, string, List<string>>? ContinueArguments { get; init; }
    public bool EffortAtLaunch { get; init; }

    /// <summary>Whether it was seen to read AGENTS.md (CLAUDE.md …) in its working folder when Folio starts it. The others
    /// get the instructions with a session's first message: Grok does not read them over its protocol, and would know
    /// nothing of the user's rules, memory and skills. As on macOS.</summary>
    public bool ReadsInstructions => Agent is LocalAgent.Claude or LocalAgent.Codex or LocalAgent.Pi or LocalAgent.Antigravity or LocalAgent.Deepseek or LocalAgent.Codebuddy;

    public List<string> LaunchArguments(ChatSetup setup) => setup.ViaAdapter ? [.. setup.ExtraArguments] : [.. Arguments(setup), .. setup.ExtraArguments];

    public Dictionary<string, string> LaunchEnvironment(ChatSetup setup)
    {
        var environment = new Dictionary<string, string>();
        if (Agent == LocalAgent.Deepseek)
        {
            foreach (var (k, v) in DeepseekHarness.Environment()) environment[k] = v;
            // dsh's headless profile never asks: its own sandbox, read-only, keeps the folder unchanged.
            if (setup.Access == ChatAccess.ReadOnly && !setup.ViaAdapter) environment["DSH_PERMISSION_MODE"] = "read-only";
        }
        return environment;
    }

    public List<string>? ContinueCommand(string sessionId, string workingDirectory) => ContinueArguments?.Invoke(sessionId, workingDirectory);
}

public static class ChatCatalog
{
    /// <summary>DeepSeek Harness's models (its deepseek-official provider) and their thinking levels, as its model
    /// registry states them for the DeepSeek API (pi-ai's rule: off, plus the levels the model maps).</summary>
    public static readonly (string Model, string[] Levels)[] DeepseekModels =
    [
        ("deepseek-v4-flash", ["off", "low", "high", "max"]),
        ("deepseek-v4-pro", ["off", "low", "high", "max"]),
    ];

    /// <summary>dsh takes its model and level from its profile: a patch layer (<c>--patch</c>) replaces the
    /// default-model entry.</summary>
    public static List<string> DeepseekPatch(ChatSetup setup)
    {
        var model = setup.Model?.Trim() ?? "";
        var effort = setup.Effort?.Trim() ?? "";
        if ((model.Length == 0 && effort.Length == 0) || setup.ViaAdapter) return [];
        var yaml = $"- id: agent-default-model\n  config:\n    provider: deepseek-official\n    model: {(model.Length == 0 ? "deepseek-v4-flash" : model)}\n";
        if (effort.Length > 0) yaml += $"    reasoningEffort: {effort}\n";
        var file = Path.Combine(setup.WorkingDirectory, ".folio-dsh-model.yml");
        try { File.WriteAllText(file, yaml); } catch { return []; }
        return ["--patch", file];
    }

    public static List<string> Option(string flag, string? value) =>
        string.IsNullOrWhiteSpace(value) ? [] : [flag, value.Trim()];

    public static CatalogEntry Entry(LocalAgent agent)
    {
        var command = agent.Command();
        CatalogEntry Acp(string[] baseArguments, IReadOnlyList<string>? login = null, string? model = null, string? effort = null,
                         string[]? ask = null, string? resume = null, bool before = false) => new()
        {
            Agent = agent, Driver = DriverKind.Acp, LoginCommand = login ?? [command], EffortAtLaunch = effort != null,
            Arguments = setup =>
            {
                var options = new List<string>();
                if (setup.Access == ChatAccess.ReadOnly && ask != null) options.AddRange(ask);
                if (model != null) options.AddRange(Option(model, setup.Model));
                if (effort != null) options.AddRange(Option(effort, setup.Effort));
                return before ? [.. options, .. baseArguments] : [.. baseArguments, .. options];
            },
            ContinueArguments = resume == null ? null : (id, _) => [command, resume, id],
        };
        return agent switch
        {
            LocalAgent.Claude => new CatalogEntry
            {
                Agent = agent, Driver = DriverKind.Claude, LoginCommand = ["claude"], EffortAtLaunch = true,
                Arguments = setup =>
                {
                    List<string> a = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                                      "--include-partial-messages", "--permission-prompt-tool", "stdio"];
                    if (setup.Access == ChatAccess.ReadOnly) a.AddRange(["--permission-mode", "default"]);
                    a.AddRange(Option("--model", setup.Model));
                    a.AddRange(Option("--effort", setup.Effort));
                    a.AddRange(Option("--resume", setup.ResumeId));
                    if (setup.McpServers.Count > 0) a.AddRange(["--mcp-config", ClaudeStreamDriver.McpConfig(setup.McpServers)]);
                    a.AddRange(ClaudeMemory.Arguments(setup.WorkingDirectory));
                    return a;
                },
                ContinueArguments = (id, folder) => ["claude", "--resume", id, .. ClaudeMemory.Arguments(folder)],
            },
            LocalAgent.Codex => new CatalogEntry
            {
                Agent = agent, Driver = DriverKind.Codex, LoginCommand = ["codex", "login"], Arguments = _ => ["app-server"],
                ContinueArguments = (id, _) => ["codex", "resume", id],
            },
            LocalAgent.Antigravity => new CatalogEntry
            {
                Agent = agent, Driver = DriverKind.Agy, LoginCommand = ["agy"], EffortAtLaunch = true,
                Arguments = setup =>
                {
                    var a = new List<string>();
                    // Print mode has no permission callback: plan mode reads and answers without changing the folder.
                    if (setup.Access == ChatAccess.ReadOnly) a.AddRange(["--mode", "plan"]);
                    a.AddRange(Option("--model", setup.Model));
                    if (LocalAgents.EffortInModelName(setup.Model) == null && string.IsNullOrWhiteSpace(setup.Model)) a.AddRange(Option("--effort", setup.Effort));
                    a.AddRange(Option("--conversation", setup.ResumeId));
                    return [.. a, "--input-format", "stream-json", "--output-format", "stream-json", "-p="];
                },
                ContinueArguments = (id, _) => ["agy", "--conversation", id],
            },
            LocalAgent.Pi => new CatalogEntry
            {
                Agent = agent, Driver = DriverKind.Pi, LoginCommand = ["pi"],
                Arguments = setup =>
                {
                    List<string> a = ["--mode", "rpc", "--session-dir", PiRpcDriver.SessionFolder(setup.WorkingDirectory)];
                    // pi never asks before a tool runs: read-only means only its reading tools are there.
                    if (setup.Access == ChatAccess.ReadOnly) a.AddRange(["--tools", "read,grep,find,ls"]);
                    a.AddRange(Option("--model", setup.Model));
                    a.AddRange(Option("--thinking", setup.Effort));
                    a.AddRange(Option("--session", setup.ResumeId));
                    return a;
                },
                ContinueArguments = (id, folder) => ["pi", "--session-dir", PiRpcDriver.SessionFolder(folder), "--session", id],
            },
            LocalAgent.Deepseek => new CatalogEntry
            {
                Agent = agent, Driver = DriverKind.OneShot, LoginCommand = ["dsh", "--profile", "tui"], EffortAtLaunch = true,
                Arguments = setup => ["--profile", "headless", .. DeepseekPatch(setup)],
            },
            LocalAgent.Amp => new CatalogEntry
            {
                Agent = agent, Driver = DriverKind.OneShot, LoginCommand = ["amp", "login"], EffortAtLaunch = true, Arguments = _ => ["-x"],
            },
            LocalAgent.Gemini => Acp(["--acp"], model: "-m", resume: "--resume"),
            LocalAgent.Grok => Acp(["agent", "stdio"], login: ["grok", "login"], model: "-m", effort: "--reasoning-effort",
                                   ask: ["--permission-mode", "default"], resume: "--resume", before: true),
            LocalAgent.Codebuddy => Acp(["--acp"], model: "--model", effort: "--effort", ask: ["--permission-mode", "default"], resume: "--resume"),
            LocalAgent.Hermes => Acp(["acp"], login: ["hermes", "setup"], resume: "--resume"),
            LocalAgent.Openclaw => Acp(["acp"], login: ["openclaw", "gateway"]),
            LocalAgent.Copilot => Acp(["--acp"], model: "--model", resume: "--resume"),
            LocalAgent.Cursor => Acp(["acp"], login: [command, "login"], resume: "--resume"),
            LocalAgent.Qwen => Acp(["--acp"], model: "-m", resume: "--resume"),
            LocalAgent.Opencode => Acp(["acp"], login: ["opencode", "auth", "login"]),
            LocalAgent.Kiro => Acp(["acp"], login: ["kiro-cli", "login"]),
            LocalAgent.Cline => Acp(["--acp"]),
            LocalAgent.Kimi => Acp(["acp"]),
            LocalAgent.Droid => Acp(["exec", "--output-format", "acp-daemon"]),
            LocalAgent.Goose => Acp(["acp"], login: ["goose", "configure"]),
            _ => throw new ArgumentOutOfRangeException(nameof(agent)),
        };
    }
}
