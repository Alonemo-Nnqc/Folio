using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Folio.Core.Agent;
using Folio.Core.Translate.Services;

namespace Folio.Core.Chat;

// Port of macos/.../FolioChat/Drivers/CodexDriver.swift.

/// <summary>`codex app-server`: initialize → thread/start (or thread/resume) → turn/start, with item/* and turn/*
/// notifications. Read-only is Codex's own sandbox; anything else comes back as an approval request.</summary>
public sealed class CodexDriver : ChatDriverBase
{
    readonly IChatTransport _transport;
    readonly JsonRpcPeer _peer;
    readonly PermissionGate _gate;
    readonly object _lock = new();
    string? _threadId, _turnId, _model, _effort, _pendingModel, _pendingEffort;
    TaskCompletionSource<StopReason>? _turnEnded;
    List<JsonNode> _models = [];
    readonly HashSet<string> _summarized = [];
    readonly Dictionary<string, List<string>> _changes = [];
    bool _closing;

    public CodexDriver(ChatSetup setup, IChatTransport transport) : base(setup)
    {
        _transport = transport;
        _peer = new JsonRpcPeer(transport);
        _gate = new PermissionGate(setup.Access, Emit);
    }

    public static CodexDriver Create(ChatSetup setup)
    {
        var entry = ChatCatalog.Entry(setup.Agent);
        return new CodexDriver(setup, new ChatProcess(new ChatLaunch(setup.Executable, entry.LaunchArguments(setup), setup.WorkingDirectory, entry.LaunchEnvironment(setup))));
    }

    public override async Task Start()
    {
        _peer.Start(HandleRequest, HandleNotification, () =>
        {
            TaskCompletionSource<StopReason>? waiting;
            bool closing;
            lock (_lock) { waiting = _turnEnded; _turnEnded = null; closing = _closing; }
            if (closing)
            {
                waiting?.TrySetResult(StopReason.Cancelled);
                return Task.CompletedTask;
            }
            var failure = ChatFailures.Ended(_transport.Diagnostics, LocalAgent.Codex);
            if (waiting != null) waiting.TrySetException(failure); else Emit(new ChatEvent.Failed(failure));
            return Task.CompletedTask;
        });
        try
        {
            await _peer.Request("initialize", new JsonObject { ["clientInfo"] = new JsonObject { ["name"] = "folio", ["title"] = "Folio", ["version"] = AcpDriver.FolioVersion } });
            _peer.Notify("initialized");
        }
        catch (Exception e) { throw Failure(e); }
        try
        {
            var list = await _peer.Request("model/list", new JsonObject());
            lock (_lock) _models = list.At("data").Items().Where(m => m.At("hidden").Bool() != true).Select(m => m!.DeepClone()).ToList();
        }
        catch { }
        // Probing: the models are all that was wanted, and starting a thread would leave it in Codex's history.
        if (Setup.Probing)
        {
            PublishOptions();
            return;
        }

        JsonObject Parameters()
        {
            var p = new JsonObject { ["cwd"] = Setup.WorkingDirectory };
            if (Setup.Access == ChatAccess.ReadOnly) { p["sandbox"] = "read-only"; p["approvalPolicy"] = "on-request"; }
            else if (Setup.Access == ChatAccess.Full) { p["sandbox"] = "danger-full-access"; p["approvalPolicy"] = "never"; }
            if (Setup.Instructions.Length > 0) p["developerInstructions"] = Setup.Instructions;
            if (!string.IsNullOrWhiteSpace(Setup.Model)) p["model"] = Setup.Model;
            if (Setup.McpServers.Count > 0)
            {
                var servers = new JsonObject();
                foreach (var s in Setup.McpServers)
                    servers[s.Name] = new JsonObject
                    {
                        ["command"] = s.Command, ["args"] = new JsonArray([.. s.Arguments.Select(a => (JsonNode)JsonValue.Create(a))]),
                        ["env"] = new JsonObject(s.Environment.Select(kv => new KeyValuePair<string, JsonNode?>(kv.Key, kv.Value))),
                    };
                p["config"] = new JsonObject { ["mcp_servers"] = servers };
            }
            return p;
        }
        JsonNode? result = null;
        if (Setup.ResumeId is { } resume)
        {
            var p = Parameters();
            p["threadId"] = resume;
            p["excludeTurns"] = true;
            try { result = await _peer.Request("thread/resume", p); } catch { result = null; }
        }
        if (result == null)
        {
            try { result = await _peer.Request("thread/start", Parameters()); }
            catch (Exception e) { throw Failure(e); }
        }
        if (result.At("thread").At("id").Str() is not { } id) throw new ChatFailure(FailureKind.Crashed, Loc.S("智能体没有创建会话"), new FailureAction("retry"));
        lock (_lock)
        {
            _threadId = id;
            _model = result.At("model").Str() ?? result.At("thread").At("model").Str();
            _effort = Setup.Effort ?? result.At("reasoningEffort").Str();
            if (!string.IsNullOrEmpty(Setup.Effort)) _pendingEffort = Setup.Effort;
        }
        Emit(new ChatEvent.SessionStarted(id));
        PublishOptions();
    }

    public override async Task<StopReason> Prompt(IReadOnlyList<PromptBlock> blocks)
    {
        var thread = _threadId ?? throw new ChatFailure(FailureKind.Crashed, Loc.S("会话尚未建立"));
        var input = new JsonArray();
        var text = PromptBlock.PlainText(blocks);
        if (text.Length > 0) input.Add(new JsonObject { ["type"] = "text", ["text"] = text });
        foreach (var image in blocks.OfType<PromptBlock.Image>())
        {
            var path = Path.Combine(Path.GetTempPath(), $"folio-chat-{Guid.NewGuid()}.{(image.MimeType.EndsWith("png") ? "png" : "jpg")}");
            await File.WriteAllBytesAsync(path, image.Data);
            input.Add(new JsonObject { ["type"] = "localImage", ["path"] = path });
        }
        var p = new JsonObject { ["threadId"] = thread, ["input"] = input };
        var waiting = new TaskCompletionSource<StopReason>(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (_lock)
        {
            if (_pendingModel != null) p["model"] = _pendingModel;
            if (_pendingEffort != null) p["effort"] = _pendingEffort;
            _pendingModel = _pendingEffort = null;
            _turnEnded = waiting;
        }
        try
        {
            var started = await _peer.Request("turn/start", p);
            lock (_lock) _turnId = started.At("turn").At("id").Str();
        }
        catch (Exception e)
        {
            lock (_lock) _turnEnded = null;
            throw Failure(e);
        }
        return await waiting.Task;
    }

    public override async Task Cancel()
    {
        _gate.CancelAll();
        string? thread, turn;
        lock (_lock) { thread = _threadId; turn = _turnId; }
        if (thread == null || turn == null) return;
        try { await _peer.Request("turn/interrupt", new JsonObject { ["threadId"] = thread, ["turnId"] = turn }); } catch { }
    }

    public override Task Answer(string permissionId, PermissionAnswer answer)
    {
        _gate.Answer(permissionId, answer);
        return Task.CompletedTask;
    }

    /// <summary>Codex takes the model and level with each turn: the choice applies from the next message.</summary>
    public override Task<bool> SetOption(string id, string value)
    {
        lock (_lock)
        {
            if (id == LegacyModelId)
            {
                _model = _pendingModel = value;
                var levels = Levels(value, _models);
                if (_effort != null && levels.Count > 0 && !levels.Contains(_effort)) _effort = _pendingEffort = DefaultLevel(value, _models);
            }
            else _effort = _pendingEffort = value;
        }
        PublishOptions();
        return Task.FromResult(true);
    }

    public override Task Close()
    {
        lock (_lock) _closing = true;
        _gate.CancelAll();
        _peer.Close();
        _transport.CloseInput();
        _transport.Terminate();
        return Task.CompletedTask;
    }

    static JsonNode? ModelEntry(string? model, IEnumerable<JsonNode> models) => models.FirstOrDefault(m => m.At("id").Str() == model || m.At("model").Str() == model);
    static List<string> Levels(string? model, IEnumerable<JsonNode> models) =>
        ModelEntry(model, models).At("supportedReasoningEfforts").Items().Select(l => l.At("reasoningEffort").Str()).OfType<string>().ToList();
    static string? DefaultLevel(string? model, IEnumerable<JsonNode> models) => ModelEntry(model, models).At("defaultReasoningEffort").Str();

    void PublishOptions()
    {
        var options = new List<ConfigOption>();
        lock (_lock)
        {
            if (_models.Count > 0)
                options.Add(new ConfigOption(LegacyModelId, "Model", OptionCategory.Model, _model,
                    _models.Where(m => m.At("id").Str() != null).Select(m => new OptionChoice(m.At("id").Str()!, m.At("displayName").Str() ?? m.At("id").Str()!, m.At("description").Str(),
                        m.At("supportedReasoningEfforts") is JsonArray listed ? listed.Select(l => l.At("reasoningEffort").Str()).OfType<string>().ToList() : null)).ToList()));
            var entry = ModelEntry(_model, _models);
            var levels = entry.At("supportedReasoningEfforts").Items();
            if (levels.Count > 0)
                options.Add(new ConfigOption(LegacyEffortId, "Effort", OptionCategory.Effort, _effort ?? entry.At("defaultReasoningEffort").Str(),
                    levels.Where(l => l.At("reasoningEffort").Str() != null).Select(l => new OptionChoice(l.At("reasoningEffort").Str()!, l.At("reasoningEffort").Str()!, l.At("description").Str())).ToList()));
        }
        Emit(new ChatEvent.Options(options));
    }

    async Task<JsonNode?> HandleRequest(string method, JsonNode? parameters)
    {
        switch (method)
        {
            case "item/commandExecution/requestApproval":
            case "item/fileChange/requestApproval":
            case "item/permissions/requestApproval":
            {
                var itemId = parameters.At("itemId").Str() ?? Guid.NewGuid().ToString();
                ToolCall call;
                if (method == "item/commandExecution/requestApproval")
                    call = new ToolCall(itemId, Command(parameters.At("command")), ToolKind.Execute, ToolStatus.Pending, parameters.At("reason").Str());
                else if (method == "item/fileChange/requestApproval")
                {
                    List<string> paths;
                    lock (_lock) paths = _changes.TryGetValue(itemId, out var known) ? known : [];
                    call = new ToolCall(itemId, paths.Count > 0 ? Path.GetFileName(paths[0]) : Loc.S("修改文件"), ToolKind.Edit, ToolStatus.Pending, parameters.At("reason").Str(), null, paths);
                }
                else call = new ToolCall(itemId, parameters.At("reason").Str() ?? Loc.S("更多权限"));
                var answer = await _gate.Decide(new PermissionRequest(Guid.NewGuid().ToString(), call, PermissionRequest.StandardOptions()));
                return new JsonObject
                {
                    ["decision"] = answer switch
                    {
                        PermissionAnswer.AllowOnce => "accept", PermissionAnswer.AllowForChat => "acceptForSession",
                        PermissionAnswer.Reject => "decline", _ => "cancel",
                    },
                };
            }
            case "execCommandApproval":
            case "applyPatchApproval":
                return new JsonObject { ["decision"] = "denied" };
            case "mcpServer/elicitation/request":
                return new JsonObject { ["action"] = "decline" };
            default:
                throw RpcError.MethodNotFound;
        }
    }

    Task HandleNotification(string method, JsonNode? parameters)
    {
        switch (method)
        {
            case "item/agentMessage/delta":
                if (parameters.At("delta").Str() is { } delta) Emit(new ChatEvent.MessageChunk(delta));
                break;
            case "item/reasoning/summaryTextDelta":
                if (parameters.At("itemId").Str() is { } summarized) lock (_lock) _summarized.Add(summarized);
                if (parameters.At("delta").Str() is { } summary) Emit(new ChatEvent.ThoughtChunk(summary));
                break;
            case "item/reasoning/summaryPartAdded":
                Emit(new ChatEvent.ThoughtChunk("\n\n"));
                break;
            case "item/reasoning/textDelta":
            {
                var id = parameters.At("itemId").Str() ?? "";
                bool known;
                lock (_lock) known = _summarized.Contains(id);
                if (!known && parameters.At("delta").Str() is { } raw) Emit(new ChatEvent.ThoughtChunk(raw));
                break;
            }
            case "item/started":
                if (ToolCallOf(parameters.At("item")) is { } started) Emit(new ChatEvent.ToolStarted(started));
                break;
            case "item/completed":
                if (ToolCallOf(parameters.At("item")) is { } done) Emit(new ChatEvent.ToolUpdated(new ToolCallPatch(done.Id, Status: done.Status, Output: done.Output, Locations: done.Locations)));
                break;
            case "turn/plan/updated":
                Emit(new ChatEvent.Plan(parameters.At("plan").Items().Where(s => s.At("step").Str() != null).Select(s => new PlanEntry(s.At("step").Str()!,
                    s.At("status").Str() switch { "completed" => "completed", "inProgress" or "in_progress" => "in_progress", _ => "pending" })).ToList()));
                break;
            case "thread/tokenUsage/updated":
            {
                var usage = parameters.At("tokenUsage");
                Emit(new ChatEvent.Usage(new ChatUsage(usage.At("total").At("inputTokens").Int(), usage.At("total").At("outputTokens").Int(),
                    usage.At("last").At("totalTokens").Int(), usage.At("modelContextWindow").Int())));
                break;
            }
            case "turn/completed":
            {
                var turn = parameters.At("turn");
                TaskCompletionSource<StopReason>? waiting;
                lock (_lock) { waiting = _turnEnded; _turnEnded = null; _turnId = null; }
                switch (turn.At("status").Str())
                {
                    case "failed":
                        waiting?.TrySetException(ChatFailures.From(turn.At("error").At("message").Str() ?? Loc.S("智能体没有说明原因"), LocalAgent.Codex));
                        break;
                    case "interrupted":
                        Emit(new ChatEvent.TurnEnded(StopReason.Cancelled));
                        waiting?.TrySetResult(StopReason.Cancelled);
                        break;
                    default:
                        Emit(new ChatEvent.TurnEnded(StopReason.EndTurn));
                        waiting?.TrySetResult(StopReason.EndTurn);
                        break;
                }
                break;
            }
            case "error":
                if (parameters.At("willRetry").Bool() == true && parameters.At("error").At("message").Str() is { } retry) Emit(new ChatEvent.Status(retry));
                break;
        }
        return Task.CompletedTask;
    }

    ToolCall? ToolCallOf(JsonNode? item)
    {
        if (item.At("id").Str() is not { } id) return null;
        var status = item.At("status").Str() switch
        {
            "completed" => ToolStatus.Completed, "failed" or "declined" => ToolStatus.Failed, _ => ToolStatus.InProgress,
        };
        switch (item.At("type").Str())
        {
            case "commandExecution":
            {
                var actions = item.At("commandActions").Items().Select(a => a.At("type").Str()).OfType<string>().ToList();
                var kind = actions.Count > 0 && actions.All(a => a is "read" or "listFiles") ? ToolKind.Read
                    : actions.Count > 0 && actions.All(a => a is "read" or "listFiles" or "search") ? ToolKind.Search : ToolKind.Execute;
                return new ToolCall(id, Command(item.At("command")), kind, status, Output: ToolCall.Shortened(item.At("aggregatedOutput").Str()));
            }
            case "fileChange":
            {
                var paths = item.At("changes").Items().Select(c => c.At("path").Str()).OfType<string>().ToList();
                lock (_lock) _changes[id] = paths;
                return new ToolCall(id, string.Join(", ", paths.Select(Path.GetFileName)), ToolKind.Edit, status, Locations: paths);
            }
            case "mcpToolCall":
            {
                var server = item.At("server").Str() ?? "";
                var tool = item.At("tool").Str() ?? "";
                var result = string.Join("\n", item.At("result").At("content").Items().Select(c => c.At("text").Str()).OfType<string>());
                bool failed = item.At("error") is JsonObject;
                return new ToolCall(id, server.Length == 0 ? tool : $"{server} · {tool}", item.At("readOnlyHint").Bool() == true ? ToolKind.Read : ToolKind.Other,
                    failed ? ToolStatus.Failed : status, ToolInput.Summary(item.At("arguments")),
                    ToolCall.Shortened(result.Length > 0 ? result : item.At("error").At("message").Str()));
            }
            case "webSearch":
                return new ToolCall(id, item.At("query").Str() ?? "", ToolKind.Fetch, item.At("results") == null ? ToolStatus.InProgress : ToolStatus.Completed);
            case "imageView":
                return new ToolCall(id, Path.GetFileName(item.At("path").Str() ?? ""), ToolKind.Read, ToolStatus.Completed);
            default:
                return null;
        }
    }

    /// <summary>`/bin/zsh -lc 'cat paper.md'` (or PowerShell's `pwsh -Command "…"`) → the command itself.</summary>
    public static string Command(JsonNode? value)
    {
        var text = value.Str() ?? string.Join(' ', value.StringList());
        var match = Regex.Match(text, @"^\/bin\/(?:ba|z)?sh -l?c (?:'(.*)'|""(.*)"")$", RegexOptions.Singleline);
        if (match.Success) return match.Groups[1].Success ? match.Groups[1].Value : match.Groups[2].Value;
        match = Regex.Match(text, @"^(?:""?[^""]*(?:pwsh|powershell)(?:\.exe)?""?) (?:-NoProfile )?-Command (?:'(.*)'|""(.*)"")$", RegexOptions.Singleline | RegexOptions.IgnoreCase);
        if (match.Success) return match.Groups[1].Success ? match.Groups[1].Value : match.Groups[2].Value;
        return text;
    }

    Exception Failure(Exception error) => error switch
    {
        ChatFailure failure => failure,
        RpcError { IsClosed: true } => ChatFailures.Ended(_transport.Diagnostics, LocalAgent.Codex),
        RpcError rpc => ChatFailures.From(rpc.Description, LocalAgent.Codex),
        _ => ChatFailures.From(error.Message, LocalAgent.Codex),
    };
}
