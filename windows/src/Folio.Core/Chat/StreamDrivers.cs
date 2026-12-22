using System.Collections.Concurrent;
using System.Text.Json.Nodes;
using Folio.Core.Agent;
using Folio.Core.Translate.Services;

namespace Folio.Core.Chat;

// Port of macos/.../FolioChat/Drivers/ClaudeStreamDriver.swift, PiRPCDriver.swift and AgyStreamDriver.swift.

/// <summary>Claude Code's streaming protocol: stream-json both ways, control requests both ways (initialize, interrupt,
/// set_model from Folio; can_use_tool from Claude, because of `--permission-prompt-tool stdio`).</summary>
public sealed class ClaudeStreamDriver : ChatDriverBase
{
    readonly IChatTransport _transport;
    readonly PermissionGate _gate;
    readonly ConcurrentDictionary<string, TaskCompletionSource<JsonNode?>> _controls = new();
    readonly ConcurrentDictionary<string, ToolCall> _tools = new();
    readonly object _lock = new();
    TaskCompletionSource<StopReason>? _turnEnded;
    bool _cancelled, _streamed, _closing;
    string? _sessionId, _model, _effort;
    List<JsonNode> _models = [];

    public ClaudeStreamDriver(ChatSetup setup, IChatTransport transport) : base(setup)
    {
        _transport = transport;
        _gate = new PermissionGate(setup.Access, Emit);
        _model = setup.Model;
        _effort = setup.Effort;
    }

    public static ClaudeStreamDriver Create(ChatSetup setup)
    {
        var entry = ChatCatalog.Entry(setup.Agent);
        return new ClaudeStreamDriver(setup, new ChatProcess(new ChatLaunch(setup.Executable, entry.LaunchArguments(setup), setup.WorkingDirectory, entry.LaunchEnvironment(setup))));
    }

    /// <summary>`--mcp-config` takes the servers as JSON text.</summary>
    public static string McpConfig(IReadOnlyList<McpServerSpec> servers)
    {
        var o = new JsonObject();
        foreach (var s in servers)
            o[s.Name] = new JsonObject
            {
                ["type"] = "stdio", ["command"] = s.Command, ["args"] = new JsonArray([.. s.Arguments.Select(a => (JsonNode)JsonValue.Create(a))]),
                ["env"] = new JsonObject(s.Environment.Select(kv => new KeyValuePair<string, JsonNode?>(kv.Key, kv.Value))),
            };
        return Json.Encode(new JsonObject { ["mcpServers"] = o });
    }

    public override async Task Start()
    {
        _ = Task.Run(async () =>
        {
            await foreach (var line in _transport.Lines.ReadAllAsync())
            {
                JsonNode? message;
                try { message = JsonNode.Parse(line); } catch { continue; }
                if (message != null) await Receive(message);
            }
            Ended();
        });
        JsonNode? info;
        try { info = await Control(new JsonObject { ["subtype"] = "initialize" }); }
        catch (Exception e) { throw Failure(e); }
        lock (_lock) _models = info.At("models").Items().Select(m => m!.DeepClone()).ToList();
        Emit(new ChatEvent.Commands(Commands(info.At("commands"))));
        PublishOptions();
        // Signed in nowhere: say so now, not after the first question.
        if (info.At("account").At("tokenSource").Str() == "none" && info.At("account").At("apiKeySource") == null)
            throw new ChatFailure(FailureKind.NeedsSetup, Loc.S("Claude Code 尚未登录"), new FailureAction("terminal", ["claude"], Loc.S("在终端中登录")));
        if (Setup.ResumeId is { } resume)
        {
            lock (_lock) _sessionId = resume;
            Emit(new ChatEvent.SessionStarted(resume));
        }
    }

    static List<ChatCommand> Commands(JsonNode? list) => list.Items().Where(c => c.At("name").Str() != null)
        .Select(c => new ChatCommand(c.At("name").Str()!, c.At("description").Str() ?? "", c.At("argumentHint").Str())).ToList();

    public static JsonArray Content(IReadOnlyList<PromptBlock> blocks)
    {
        var content = new JsonArray();
        // Documents first, as Anthropic advises.
        foreach (var file in blocks.OfType<PromptBlock.File>().Where(f => File.Exists(f.Path)))
            content.Add(new JsonObject { ["type"] = "document", ["title"] = file.Name, ["source"] = new JsonObject { ["type"] = "base64", ["media_type"] = "application/pdf", ["data"] = Convert.ToBase64String(File.ReadAllBytes(file.Path)) } });
        var text = PromptBlock.PlainText(blocks);
        if (text.Length > 0) content.Add(new JsonObject { ["type"] = "text", ["text"] = text });
        foreach (var image in blocks.OfType<PromptBlock.Image>())
            content.Add(new JsonObject { ["type"] = "image", ["source"] = new JsonObject { ["type"] = "base64", ["media_type"] = image.MimeType, ["data"] = Convert.ToBase64String(image.Data) } });
        return content;
    }

    public override Task<StopReason> Prompt(IReadOnlyList<PromptBlock> blocks)
    {
        var waiting = new TaskCompletionSource<StopReason>(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (_lock) { _turnEnded = waiting; _cancelled = false; _streamed = false; }
        try { _transport.Send(Json.WireLine(new JsonObject { ["type"] = "user", ["message"] = new JsonObject { ["role"] = "user", ["content"] = Content(blocks) } })); }
        catch
        {
            lock (_lock) _turnEnded = null;
            throw ChatFailures.Ended(_transport.Diagnostics, LocalAgent.Claude);
        }
        return waiting.Task;
    }

    public override async Task Cancel()
    {
        lock (_lock) _cancelled = true;
        _gate.CancelAll();
        try { await Control(new JsonObject { ["subtype"] = "interrupt" }); } catch { }
    }

    public override Task Answer(string permissionId, PermissionAnswer answer)
    {
        _gate.Answer(permissionId, answer);
        return Task.CompletedTask;
    }

    public override async Task<bool> SetOption(string id, string value)
    {
        // The thinking level is given when Claude starts: the session is resumed with the new one.
        if (id != LegacyModelId) return false;
        try { await Control(new JsonObject { ["subtype"] = "set_model", ["model"] = value }); } catch { return false; }
        lock (_lock) _model = value;
        PublishOptions();
        return true;
    }

    /// <summary>(A version without it answers with an error.)</summary>
    public override async Task<bool> SetTitle(string title)
    {
        try { await Control(new JsonObject { ["subtype"] = "rename_session", ["title"] = title, ["source"] = "host" }); return true; }
        catch { return false; }
    }

    public override Task Close()
    {
        lock (_lock) _closing = true;
        _gate.CancelAll();
        _transport.CloseInput();
        _transport.Terminate();
        foreach (var id in _controls.Keys.ToList()) if (_controls.TryRemove(id, out var c)) c.TrySetException(RpcError.Closed);
        TaskCompletionSource<StopReason>? turn;
        lock (_lock) { turn = _turnEnded; _turnEnded = null; }
        turn?.TrySetResult(StopReason.Cancelled);
        return Task.CompletedTask;
    }

    /// What the last request to the model held (its context), and that model.
    (int Tokens, string Model)? _context;

    Task<JsonNode?> Control(JsonObject request)
    {
        var id = Guid.NewGuid().ToString();
        var waiting = new TaskCompletionSource<JsonNode?>(TaskCreationOptions.RunContinuationsAsynchronously);
        _controls[id] = waiting;
        try { _transport.Send(Json.WireLine(new JsonObject { ["type"] = "control_request", ["request_id"] = id, ["request"] = request })); }
        catch { _controls.TryRemove(id, out _); waiting.TrySetException(RpcError.Closed); }
        return waiting.Task;
    }

    void Reply(string requestId, JsonObject response) =>
        _transport.Send(Json.WireLine(new JsonObject { ["type"] = "control_response", ["response"] = new JsonObject { ["subtype"] = "success", ["request_id"] = requestId, ["response"] = response } }));

    async Task Receive(JsonNode message)
    {
        switch (message.At("type").Str())
        {
            case "control_response":
            {
                var response = message.At("response");
                if (response.At("request_id").Str() is not { } id || !_controls.TryRemove(id, out var waiting)) return;
                if (response.At("subtype").Str() == "error") waiting.TrySetException(new RpcError(-32603, response.At("error").Str() ?? "error"));
                else waiting.TrySetResult(response.At("response")?.DeepClone());
                return;
            }
            case "control_request":
            {
                if (message.At("request_id").Str() is not { } id) return;
                var request = message.At("request")!.DeepClone();
                if (request.At("subtype").Str() == "can_use_tool") _ = Task.Run(() => AskPermission(id, request));
                else try { _transport.Send(Json.WireLine(new JsonObject { ["type"] = "control_response", ["response"] = new JsonObject { ["subtype"] = "error", ["request_id"] = id, ["error"] = "unsupported" } })); } catch { }
                return;
            }
            case "control_cancel_request":
                if (message.At("request_id").Str() is { } withdrawn) _gate.Answer(withdrawn, PermissionAnswer.Cancelled);
                return;
            case "system":
                switch (message.At("subtype").Str())
                {
                    case "init":
                        if (message.At("session_id").Str() is { } session)
                        {
                            bool changed;
                            lock (_lock) { changed = _sessionId != session; _sessionId = session; }
                            if (changed) Emit(new ChatEvent.SessionStarted(session));
                        }
                        break;
                    case "commands_changed":
                        Emit(new ChatEvent.Commands(Commands(message.At("commands"))));
                        break;
                    case "compact_boundary":
                        Emit(new ChatEvent.Status(Loc.S("已压缩上下文")));
                        break;
                }
                return;
            case "stream_event":
            {
                var e = message.At("event");
                if (e.At("type").Str() != "content_block_delta" || message.At("parent_tool_use_id").Str() != null) return;
                var delta = e.At("delta");
                switch (delta.At("type").Str())
                {
                    case "text_delta" when delta.At("text").Str() is { } t:
                        lock (_lock) _streamed = true;
                        Emit(new ChatEvent.MessageChunk(t));
                        break;
                    case "thinking_delta" when delta.At("thinking").Str() is { } t:
                        lock (_lock) _streamed = true;
                        Emit(new ChatEvent.ThoughtChunk(t));
                        break;
                }
                return;
            }
            case "assistant":
            {
                if (message.At("parent_tool_use_id").Str() != null) return;
                bool streamed;
                lock (_lock) { streamed = _streamed; _streamed = false; }
                if (message.At("message").At("usage") is { } held && message.At("message").At("model").Str() is { } answering)
                {
                    var tokens = new[] { "input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens" }.Sum(k => held.At(k).Int() ?? 0);
                    if (tokens > 0) _context = (tokens, answering);
                }
                foreach (var block in message.At("message").At("content").Items())
                {
                    switch (block.At("type").Str())
                    {
                        case "text" when !streamed && block.At("text").Str() is { } t: Emit(new ChatEvent.MessageChunk(t)); break;
                        case "thinking" when !streamed && block.At("thinking").Str() is { } t: Emit(new ChatEvent.ThoughtChunk(t)); break;
                        case "tool_use" when block != null: ToolUse(block); break;
                    }
                }
                return;
            }
            case "user":
                foreach (var block in message.At("message").At("content").Items().Where(b => b.At("type").Str() == "tool_result"))
                {
                    if (block.At("tool_use_id").Str() is not { } id) continue;
                    var content = block.At("content");
                    var text = content.Str() ?? string.Join("\n", content.Items().Select(c => c.At("text").Str()).OfType<string>());
                    Emit(new ChatEvent.ToolUpdated(new ToolCallPatch(id, Status: block.At("is_error").Bool() == true ? ToolStatus.Failed : ToolStatus.Completed, Output: text)));
                }
                return;
            case "result":
            {
                TaskCompletionSource<StopReason>? waiting;
                bool cancelled;
                lock (_lock) { waiting = _turnEnded; _turnEnded = null; cancelled = _cancelled; }
                var usage = message.At("usage");
                // The window's size comes with the turn's totals, by model ("claude-opus-…", or with "[1m]" after it).
                var size = _context is { } context && message.At("modelUsage") is JsonObject models
                    ? models.FirstOrDefault(m => m.Key == context.Model || m.Key.StartsWith(context.Model + "[", StringComparison.Ordinal)).Value.At("contextWindow").Int() : null;
                Emit(new ChatEvent.Usage(new ChatUsage(usage.At("input_tokens").Int(), usage.At("output_tokens").Int(), size == null ? null : _context?.Tokens, size)));
                if (cancelled)
                {
                    Emit(new ChatEvent.TurnEnded(StopReason.Cancelled));
                    waiting?.TrySetResult(StopReason.Cancelled);
                }
                else if (message.At("is_error").Bool() == true)
                {
                    var text = message.At("result").Str() ?? string.Join("\n", message.At("errors").StringList()) ?? message.At("subtype").Str() ?? "";
                    waiting?.TrySetException(ChatFailures.From(text, LocalAgent.Claude));
                }
                else
                {
                    var reason = message.At("subtype").Str() == "error_max_turns" ? StopReason.MaxTurns : StopReason.EndTurn;
                    Emit(new ChatEvent.TurnEnded(reason));
                    waiting?.TrySetResult(reason);
                }
                await Task.CompletedTask;
                return;
            }
        }
    }

    void ToolUse(JsonNode block)
    {
        if (block.At("id").Str() is not { } id || block.At("name").Str() is not { } name) return;
        var input = block.At("input");
        if (name == "TodoWrite")
        {
            Emit(new ChatEvent.Plan(input.At("todos").Items().Where(t => t.At("content").Str() != null)
                .Select(t => new PlanEntry(t.At("content").Str()!, t.At("status").Str() ?? "pending")).ToList()));
            return;
        }
        var call = new ToolCall(id, Title(name, input), Kind(name), ToolStatus.InProgress, ToolInput.Summary(input),
            Locations: input.At("file_path").Str() is { } path ? [path] : []);
        _tools[id] = call;
        Emit(new ChatEvent.ToolStarted(call));
    }

    async Task AskPermission(string requestId, JsonNode request)
    {
        var name = request.At("tool_name").Str() ?? "";
        var input = request.At("input") ?? new JsonObject();
        var toolId = request.At("tool_use_id").Str();
        var call = toolId != null && _tools.TryGetValue(toolId, out var known) ? known : new ToolCall(toolId ?? requestId, Title(name, input), Kind(name), Input: ToolInput.Summary(input));
        var answer = await _gate.Decide(new PermissionRequest(requestId, call, PermissionRequest.StandardOptions()));
        try
        {
            Reply(requestId, answer switch
            {
                PermissionAnswer.AllowOnce or PermissionAnswer.AllowForChat => new JsonObject { ["behavior"] = "allow", ["updatedInput"] = input.DeepClone() },
                PermissionAnswer.Reject => new JsonObject { ["behavior"] = "deny", ["message"] = "The user declined this in Folio (the reading chat is read-only)." },
                _ => new JsonObject { ["behavior"] = "deny", ["message"] = "Cancelled by the user.", ["interrupt"] = true },
            });
        }
        catch { }
    }

    public static ToolKind Kind(string tool) => tool switch
    {
        "Read" or "LS" or "NotebookRead" => ToolKind.Read,
        "Glob" or "Grep" or "ToolSearch" => ToolKind.Search,
        "WebFetch" or "WebSearch" => ToolKind.Fetch,
        "Edit" or "Write" or "MultiEdit" or "NotebookEdit" => ToolKind.Edit,
        "Bash" or "BashOutput" or "KillShell" or "PowerShell" => ToolKind.Execute,
        "Task" or "Skill" => ToolKind.Think,
        _ when tool.StartsWith("mcp__folio__") && FolioTools.ReadOnly.Contains(tool["mcp__folio__".Length..]) => ToolKind.Read,
        _ => ToolKind.Other,
    };

    public static string Title(string tool, JsonNode? input)
    {
        if (tool is "Read" or "Edit" or "Write" or "MultiEdit") return $"{tool} {Path.GetFileName(input.At("file_path").Str() ?? "")}";
        var name = tool.StartsWith("mcp__") ? string.Join(" · ", tool.Split("__").Skip(1)) : tool;
        var detail = ToolInput.Summary(input);
        return detail == null || detail.StartsWith('{') ? name : $"{name} {detail[..Math.Min(120, detail.Length)]}";
    }

    void PublishOptions()
    {
        var options = new List<ConfigOption>();
        lock (_lock)
        {
            if (_models.Count == 0) { Emit(new ChatEvent.Options(options)); return; }
            options.Add(new ConfigOption(LegacyModelId, "Model", OptionCategory.Model, _model ?? "default",
                _models.Where(m => m.At("value").Str() != null).Select(m => new OptionChoice(m.At("value").Str()!, m.At("displayName").Str() ?? m.At("value").Str()!, m.At("description").Str(),
                    m.At("supportsEffort").Bool() == false ? [] : m.At("supportedEffortLevels") is JsonArray ? m.At("supportedEffortLevels").StringList() : null)).ToList()));
            var chosen = _models.FirstOrDefault(m => m.At("value").Str() == (_model ?? "default"));
            var levels = chosen.At("supportedEffortLevels").StringList();
            if (levels.Count > 0) options.Add(new ConfigOption(LegacyEffortId, "Effort", OptionCategory.Effort, _effort, levels.Select(l => new OptionChoice(l, l)).ToList()));
        }
        Emit(new ChatEvent.Options(options));
    }

    void Ended()
    {
        TaskCompletionSource<StopReason>? turn;
        bool closing;
        lock (_lock) { turn = _turnEnded; _turnEnded = null; closing = _closing; }
        if (closing)
        {
            // Close() may find nothing left to answer: whoever takes the turn ends it, or it would wait forever.
            turn?.TrySetResult(StopReason.Cancelled);
            return;
        }
        var failure = ChatFailures.Ended(_transport.Diagnostics, LocalAgent.Claude);
        foreach (var id in _controls.Keys.ToList()) if (_controls.TryRemove(id, out var c)) c.TrySetException(failure);
        if (turn != null) turn.TrySetException(failure); else Emit(new ChatEvent.Failed(failure));
    }

    Exception Failure(Exception error) => error switch
    {
        ChatFailure failure => failure,
        RpcError { IsClosed: true } => ChatFailures.Ended(_transport.Diagnostics, LocalAgent.Claude),
        _ => ChatFailures.From(error.Message, LocalAgent.Claude),
    };
}

/// <summary>Folio's MCP tools that only read (the rest change the library, or the memory, and always ask).</summary>
public static class FolioTools
{
    public static readonly HashSet<string> ReadOnly = ["search_library", "list_items", "list_collections", "get_item", "read_fulltext", "view_page", "get_annotations",
        "get_note", "get_memory", "format_citations", "export_references", "find_pdf2zh_next", "get_reader_state", "go_to_page"];
}

/// <summary>`pi --mode rpc`: JSON commands with ids answered by `response` records, session events, a turn over at
/// `agent_settled`. pi never asks before a tool runs: read-only leaves it only its reading tools.</summary>
public sealed class PiRpcDriver : ChatDriverBase
{
    readonly IChatTransport _transport;
    readonly PermissionGate _gate;
    readonly ConcurrentDictionary<string, TaskCompletionSource<JsonNode?>> _responses = new();
    readonly object _lock = new();
    TaskCompletionSource<StopReason>? _turnEnded;
    string? _lastError, _model, _level;
    List<JsonNode> _models = [];
    List<string> _levels = [];
    bool _closing;

    public static string SessionFolder(string workingDirectory) => Path.Combine(workingDirectory, ".pi-sessions");

    public PiRpcDriver(ChatSetup setup, IChatTransport transport) : base(setup)
    {
        _transport = transport;
        _gate = new PermissionGate(setup.Access, Emit);
    }

    public static PiRpcDriver Create(ChatSetup setup)
    {
        Directory.CreateDirectory(SessionFolder(setup.WorkingDirectory));
        var entry = ChatCatalog.Entry(setup.Agent);
        return new PiRpcDriver(setup, new ChatProcess(new ChatLaunch(setup.Executable, entry.LaunchArguments(setup), setup.WorkingDirectory, entry.LaunchEnvironment(setup))));
    }

    /// <summary>The thinking levels pi offers for a model, by pi's own rule (pi-ai getSupportedThinkingLevels): none
    /// without reasoning; a level its thinkingLevelMap sets to null is not offered; xhigh and max only when it maps them.</summary>
    public static List<string> ThinkingLevels(JsonNode? model)
    {
        if (model.At("reasoning").Bool() != true) return [];
        var map = model.At("thinkingLevelMap") as JsonObject;
        return new[] { "off", "minimal", "low", "medium", "high", "xhigh", "max" }.Where(level =>
        {
            var present = map != null && map.TryGetPropertyValue(level, out var mapped);
            if (present && map![level] == null) return false;
            return level is not ("xhigh" or "max") || present;
        }).ToList();
    }

    public static string? Reference(JsonNode? model) =>
        model.At("id").Str() is { } id ? (model.At("provider").Str() is { } provider ? $"{provider}/{id}" : id) : null;

    public override async Task Start()
    {
        _ = Task.Run(async () =>
        {
            await foreach (var line in _transport.Lines.ReadAllAsync())
            {
                JsonNode? message;
                try { message = JsonNode.Parse(line); } catch { continue; }
                if (message != null) await Receive(message);
            }
            Ended();
        });
        JsonNode? info;
        try { info = await Command("get_state"); }
        catch (Exception e) { throw Failure(e); }
        List<JsonNode> models = [];
        List<string> levels = [];
        try { models = (await Command("get_available_models")).At("models").Items().Select(m => m!.DeepClone()).ToList(); } catch { }
        try { levels = (await Command("get_available_thinking_levels")).At("levels").StringList(); } catch { }
        lock (_lock) { _models = models; _model = Reference(info.At("model")); _levels = levels; _level = info.At("thinkingLevel").Str(); }
        try
        {
            var commands = await Command("get_commands");
            Emit(new ChatEvent.Commands(commands.At("commands").Items().Where(c => c.At("name").Str() != null).Select(c => new ChatCommand(c.At("name").Str()!, c.At("description").Str() ?? "")).ToList()));
        }
        catch { }
        PublishOptions();
        if (info.At("model") == null) throw new ChatFailure(FailureKind.NeedsSetup, Loc.S("pi 还没有选择模型"), new FailureAction("terminal", ["pi"], Loc.S("在终端中设置")));
        Emit(new ChatEvent.SessionStarted(info.At("sessionId").Str() ?? Setup.ResumeId ?? Guid.NewGuid().ToString()));
    }

    public override async Task<StopReason> Prompt(IReadOnlyList<PromptBlock> blocks)
    {
        var p = new JsonObject { ["message"] = PromptBlock.PlainText(blocks) };
        var images = blocks.OfType<PromptBlock.Image>().Select(i => (JsonNode)new JsonObject { ["type"] = "image", ["data"] = Convert.ToBase64String(i.Data), ["mimeType"] = i.MimeType }).ToList();
        if (images.Count > 0) p["images"] = new JsonArray([.. images]);
        var waiting = new TaskCompletionSource<StopReason>(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (_lock) { _turnEnded = waiting; _lastError = null; }
        try
        {
            var result = await Command("prompt", p);
            if (result.At("disposition").Str() == "handled") FinishTurn(StopReason.EndTurn);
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
        try { await Command("abort"); } catch { }
    }

    public override Task Answer(string permissionId, PermissionAnswer answer)
    {
        _gate.Answer(permissionId, answer);
        return Task.CompletedTask;
    }

    public override async Task<bool> SetOption(string id, string value)
    {
        try
        {
            if (id == LegacyModelId)
            {
                var parts = value.Split('/', 2);
                await Command("set_model", parts.Length == 2 ? new JsonObject { ["provider"] = parts[0], ["modelId"] = parts[1] } : new JsonObject { ["modelId"] = value });
                lock (_lock) _model = value;
            }
            else
            {
                await Command("set_thinking_level", new JsonObject { ["level"] = value });
                lock (_lock) _level = value;
            }
        }
        catch { return false; }
        PublishOptions();
        return true;
    }

    public override Task Close()
    {
        lock (_lock) _closing = true;
        _gate.CancelAll();
        // pi ends in order when its stdin closes.
        _transport.CloseInput();
        _ = Task.Delay(3000).ContinueWith(_ => _transport.Terminate());
        foreach (var id in _responses.Keys.ToList()) if (_responses.TryRemove(id, out var r)) r.TrySetException(RpcError.Closed);
        TaskCompletionSource<StopReason>? turn;
        lock (_lock) { turn = _turnEnded; _turnEnded = null; }
        turn?.TrySetResult(StopReason.Cancelled);
        return Task.CompletedTask;
    }

    Task<JsonNode?> Command(string type, JsonObject? parameters = null)
    {
        var id = Guid.NewGuid().ToString();
        var o = new JsonObject { ["id"] = id, ["type"] = type };
        foreach (var (k, v) in parameters ?? []) o[k] = v?.DeepClone();
        var waiting = new TaskCompletionSource<JsonNode?>(TaskCreationOptions.RunContinuationsAsynchronously);
        _responses[id] = waiting;
        try { _transport.Send(Json.WireLine(o)); }
        catch { _responses.TryRemove(id, out _); waiting.TrySetException(RpcError.Closed); }
        return waiting.Task;
    }

    void FinishTurn(StopReason reason)
    {
        TaskCompletionSource<StopReason>? waiting;
        lock (_lock) { waiting = _turnEnded; _turnEnded = null; }
        Emit(new ChatEvent.TurnEnded(reason));
        waiting?.TrySetResult(reason);
    }

    async Task Receive(JsonNode message)
    {
        switch (message.At("type").Str())
        {
            case "response":
                if (message.At("id").Str() is { } id && _responses.TryRemove(id, out var waiting))
                {
                    if (message.At("success").Bool() == false) waiting.TrySetException(new RpcError(-32603, message.At("error").Str() ?? "error"));
                    else waiting.TrySetResult(message.At("data")?.DeepClone());
                }
                break;
            case "message_update":
            {
                var e = message.At("assistantMessageEvent");
                if (e.At("type").Str() == "text_delta" && e.At("delta").Str() is { } t) Emit(new ChatEvent.MessageChunk(t));
                if (e.At("type").Str() == "thinking_delta" && e.At("delta").Str() is { } th) Emit(new ChatEvent.ThoughtChunk(th));
                break;
            }
            case "message_end":
            {
                var m = message.At("message");
                if (m.At("role").Str() == "assistant" && m.At("stopReason").Str() == "error") lock (_lock) _lastError = m.At("errorMessage").Str() ?? "error";
                break;
            }
            case "tool_execution_start":
                if (message.At("toolCallId").Str() is { } started)
                {
                    var name = message.At("toolName").Str() ?? "";
                    var detail = ToolInput.Summary(message.At("args"));
                    Emit(new ChatEvent.ToolStarted(new ToolCall(started, detail == null ? name : $"{name} {detail[..Math.Min(120, detail.Length)]}", Kind(name), ToolStatus.InProgress, detail)));
                }
                break;
            case "tool_execution_end":
                if (message.At("toolCallId").Str() is { } ended)
                {
                    var text = string.Join("\n", message.At("result").At("content").Items().Select(c => c.At("text").Str()).OfType<string>());
                    Emit(new ChatEvent.ToolUpdated(new ToolCallPatch(ended, Status: message.At("isError").Bool() == true ? ToolStatus.Failed : ToolStatus.Completed, Output: text)));
                }
                break;
            case "auto_retry_start":
                if (message.At("errorMessage").Str() is { } retry) Emit(new ChatEvent.Status(retry));
                break;
            case "compaction_start":
                Emit(new ChatEvent.Status(Loc.S("正在压缩上下文")));
                break;
            case "agent_settled":
            {
                string? error;
                lock (_lock) error = _lastError;
                bool aborted = message.At("aborted").Bool() == true;
                if (error != null && !aborted)
                {
                    TaskCompletionSource<StopReason>? turn;
                    lock (_lock) { turn = _turnEnded; _turnEnded = null; }
                    turn?.TrySetException(ChatFailures.From(error, LocalAgent.Pi));
                }
                else FinishTurn(aborted ? StopReason.Cancelled : StopReason.EndTurn);
                break;
            }
            case "extension_ui_request":
                await ExtensionRequest(message);
                break;
        }
    }

    async Task ExtensionRequest(JsonNode message)
    {
        if (message.At("id").Str() is not { } id) return;
        switch (message.At("method").Str())
        {
            case "confirm":
            {
                var title = string.Join(" — ", new[] { message.At("title").Str(), message.At("message").Str() }.OfType<string>());
                var answer = await _gate.Decide(new PermissionRequest(id, new ToolCall(id, title), PermissionRequest.StandardOptions()));
                try { _transport.Send(Json.WireLine(new JsonObject { ["type"] = "extension_ui_response", ["id"] = id, ["confirmed"] = answer is PermissionAnswer.AllowOnce or PermissionAnswer.AllowForChat })); } catch { }
                break;
            }
            case "select" or "input" or "editor":
                try { _transport.Send(Json.WireLine(new JsonObject { ["type"] = "extension_ui_response", ["id"] = id, ["cancelled"] = true })); } catch { }
                break;
            case "notify":
                if (message.At("message").Str() is { } text) Emit(new ChatEvent.Status(AgentFailure.StripAnsi(text)));
                break;
        }
    }

    public static ToolKind Kind(string tool) => tool switch
    {
        "read" or "ls" => ToolKind.Read,
        "grep" or "find" => ToolKind.Search,
        "edit" or "write" => ToolKind.Edit,
        "bash" => ToolKind.Execute,
        _ => tool.StartsWith("web") ? ToolKind.Fetch : ToolKind.Other,
    };

    void PublishOptions()
    {
        var options = new List<ConfigOption>();
        lock (_lock)
        {
            if (_models.Count > 0)
                options.Add(new ConfigOption(LegacyModelId, "Model", OptionCategory.Model, _model,
                    _models.Select(m => Reference(m) is { } r ? new OptionChoice(r, m.At("name").Str() ?? r, null, ThinkingLevels(m)) : null).OfType<OptionChoice>().ToList()));
            if (_levels.Count > 0) options.Add(new ConfigOption(LegacyEffortId, "Effort", OptionCategory.Effort, _level, _levels.Select(l => new OptionChoice(l, l)).ToList()));
        }
        Emit(new ChatEvent.Options(options));
    }

    void Ended()
    {
        TaskCompletionSource<StopReason>? turn;
        bool closing;
        lock (_lock) { turn = _turnEnded; _turnEnded = null; closing = _closing; }
        if (closing)
        {
            // Close() may find nothing left to answer: whoever takes the turn ends it, or it would wait forever.
            turn?.TrySetResult(StopReason.Cancelled);
            return;
        }
        var failure = ChatFailures.Ended(_transport.Diagnostics, LocalAgent.Pi);
        foreach (var id in _responses.Keys.ToList()) if (_responses.TryRemove(id, out var r)) r.TrySetException(failure);
        if (turn != null) turn.TrySetException(failure); else Emit(new ChatEvent.Failed(failure));
    }

    Exception Failure(Exception error) => error switch
    {
        ChatFailure failure => failure,
        RpcError { IsClosed: true } => ChatFailures.Ended(_transport.Diagnostics, LocalAgent.Pi),
        _ => ChatFailures.From(error.Message, LocalAgent.Pi),
    };
}

/// <summary>Starts an agent process; tests hand in scripted ones.</summary>
public delegate IChatTransport TransportFactory(ChatLaunch launch);

/// <summary>agy's print mode with stream-json: `{"event":"user",…}` in, init / step_update / result out. No interrupt and
/// no permission callback: stopping ends the process (the next message resumes), read-only is plan mode.</summary>
public sealed class AgyStreamDriver(ChatSetup setup, TransportFactory? factory = null) : ChatDriverBase(setup)
{
    readonly TransportFactory _factory = factory ?? (launch => new ChatProcess(launch));
    readonly object _lock = new();
    IChatTransport? _transport;
    string? _conversationId = setup.ResumeId;
    TaskCompletionSource<StopReason>? _turnEnded;
    readonly HashSet<int> _steps = [];
    bool _stopping, _closing;

    public override Task Start()
    {
        StartProcess();
        string? id;
        lock (_lock) id = _conversationId;
        if (id != null) Emit(new ChatEvent.SessionStarted(id));
        return Task.CompletedTask;
    }

    void StartProcess()
    {
        string? resume;
        lock (_lock) resume = _conversationId;
        var setup = Setup with { ResumeId = resume };
        var entry = ChatCatalog.Entry(LocalAgent.Antigravity);
        IChatTransport transport;
        try { transport = _factory(new ChatLaunch(setup.Executable, entry.LaunchArguments(setup), setup.WorkingDirectory, entry.LaunchEnvironment(setup))); }
        catch (ChatFailure) { throw; }
        catch (Exception e) { throw new ChatFailure(FailureKind.NotInstalled, e.Message); }
        lock (_lock) { _transport = transport; _stopping = false; }
        _ = Task.Run(async () =>
        {
            await foreach (var line in transport.Lines.ReadAllAsync())
            {
                JsonNode? message;
                try { message = JsonNode.Parse(line); } catch { continue; }
                if (message != null) Receive(message);
            }
            Ended(transport);
        });
    }

    public override Task<StopReason> Prompt(IReadOnlyList<PromptBlock> blocks)
    {
        bool running;
        lock (_lock) running = _transport != null;
        if (!running) StartProcess();
        var waiting = new TaskCompletionSource<StopReason>(TaskCreationOptions.RunContinuationsAsynchronously);
        IChatTransport? transport;
        lock (_lock) { _turnEnded = waiting; _steps.Clear(); transport = _transport; }
        try { transport!.Send(Json.WireLine(new JsonObject { ["event"] = "user", ["message"] = new JsonObject { ["content"] = PromptBlock.PlainText(blocks) } })); }
        catch
        {
            lock (_lock) _turnEnded = null;
            throw ChatFailures.Ended("", LocalAgent.Antigravity);
        }
        return waiting.Task;
    }

    /// <summary>agy cannot stop a turn: the process ends, and the next message continues the conversation in a new one.</summary>
    public override Task Cancel()
    {
        IChatTransport? transport;
        TaskCompletionSource<StopReason>? waiting;
        lock (_lock) { _stopping = true; transport = _transport; _transport = null; waiting = _turnEnded; _turnEnded = null; }
        transport?.Terminate();
        Emit(new ChatEvent.TurnEnded(StopReason.Cancelled));
        waiting?.TrySetResult(StopReason.Cancelled);
        return Task.CompletedTask;
    }

    public override Task Close()
    {
        IChatTransport? transport;
        TaskCompletionSource<StopReason>? waiting;
        lock (_lock) { _closing = true; transport = _transport; waiting = _turnEnded; _turnEnded = null; }
        transport?.CloseInput();
        transport?.Terminate();
        waiting?.TrySetResult(StopReason.Cancelled);
        return Task.CompletedTask;
    }

    void Receive(JsonNode message)
    {
        switch (message.At("event").Str())
        {
            case "init":
                if (message.At("conversation_id").Str() is { } id)
                {
                    bool changed;
                    lock (_lock) { changed = _conversationId != id; _conversationId = id; }
                    if (changed) Emit(new ChatEvent.SessionStarted(id));
                }
                break;
            case "step_update":
            {
                var step = message.At("step_update");
                int index = step.At("step_index").Int() ?? -1;
                switch (step.At("step_type").Str())
                {
                    case "agent_response":
                        if (step.At("thinking_delta").Str() is { Length: > 0 } thought) Emit(new ChatEvent.ThoughtChunk(thought));
                        if (step.At("text_delta").Str() is { Length: > 0 } text) Emit(new ChatEvent.MessageChunk(text));
                        break;
                    case "tool":
                    {
                        var name = step.At("tool_name").Str() ?? step.At("tool_info").At("name").Str() ?? "";
                        var stepId = $"step-{index}";
                        bool done = step.At("state").Str() == "DONE";
                        var output = step.At("tool_info").At("output").Str();
                        bool first;
                        lock (_lock) first = _steps.Add(index);
                        if (first)
                        {
                            var detail = ToolInput.Summary(step.At("tool_info").At("parameters"));
                            Emit(new ChatEvent.ToolStarted(new ToolCall(stepId, Title(name, detail), Kind(name), done ? ToolStatus.Completed : ToolStatus.InProgress, detail, ToolCall.Shortened(output))));
                        }
                        else if (done) Emit(new ChatEvent.ToolUpdated(new ToolCallPatch(stepId, Status: step.At("error") != null ? ToolStatus.Failed : ToolStatus.Completed, Output: output)));
                        break;
                    }
                }
                break;
            }
            case "result":
            {
                var result = message.At("result");
                TaskCompletionSource<StopReason>? waiting;
                lock (_lock) { waiting = _turnEnded; _turnEnded = null; }
                if (result.At("usage") is { } usage) Emit(new ChatEvent.Usage(new ChatUsage(usage.At("input_tokens").Int(), usage.At("output_tokens").Int())));
                if (result.At("status").Str() == "ERROR") waiting?.TrySetException(ChatFailures.From(result.At("error").Str() ?? "", LocalAgent.Antigravity));
                else
                {
                    Emit(new ChatEvent.TurnEnded(StopReason.EndTurn));
                    waiting?.TrySetResult(StopReason.EndTurn);
                }
                break;
            }
        }
    }

    void Ended(IChatTransport transport)
    {
        TaskCompletionSource<StopReason>? waiting = null;
        bool current, stopping, closing;
        lock (_lock)
        {
            current = ReferenceEquals(_transport, transport);
            if (current) { _transport = null; waiting = _turnEnded; _turnEnded = null; }
            stopping = _stopping;
            closing = _closing;
        }
        if (!current) return;
        if (stopping || closing)
        {
            waiting?.TrySetResult(StopReason.Cancelled);
            return;
        }
        // Between turns an ended process is no failure: the next message starts it again.
        waiting?.TrySetException(ChatFailures.Ended(transport.Diagnostics, LocalAgent.Antigravity));
    }

    public static ToolKind Kind(string tool)
    {
        var name = tool.ToLowerInvariant();
        if (name.Contains("write") || name.Contains("replace") || name.Contains("edit") || name.Contains("delete")) return ToolKind.Edit;
        if (name.Contains("command") || name.Contains("terminal") || name.StartsWith("run_")) return ToolKind.Execute;
        if (name.Contains("search") || name.Contains("grep") || name.Contains("find")) return ToolKind.Search;
        if (name.Contains("read") || name.Contains("view") || name.Contains("list")) return ToolKind.Read;
        if (name.Contains("url") || name.Contains("web") || name.StartsWith("browser")) return ToolKind.Fetch;
        return ToolKind.Other;
    }

    public static string Title(string tool, string? detail)
    {
        if (detail == null || detail.StartsWith('{')) return tool;
        var shown = Path.IsPathRooted(detail) ? Path.GetFileName(detail) : detail[..Math.Min(120, detail.Length)];
        return $"{tool} {shown}";
    }
}

/// <summary>One process per message, for agents without a session protocol (dsh's headless profile, amp without its
/// ACP adapter). The conversation so far goes with each message.</summary>
public sealed class OneShotDriver(ChatSetup setup, TransportFactory? factory = null) : ChatDriverBase(setup)
{
    readonly TransportFactory _factory = factory ?? (launch => new ChatProcess(launch));
    readonly object _lock = new();
    readonly List<HistoryTurn> _history = [.. setup.History];
    IChatTransport? _running;
    bool _cancelled;

    public const int HistoryLimit = 12_000;

    public override Task Start()
    {
        Emit(new ChatEvent.SessionStarted(Setup.ResumeId ?? Guid.NewGuid().ToString()));
        return Task.CompletedTask;
    }

    public static string Message(string text, IReadOnlyList<HistoryTurn> history)
    {
        if (history.Count == 0) return text;
        var kept = new List<string>();
        int size = 0;
        foreach (var turn in history.Reverse())
        {
            var entry = $"User: {turn.User}\n\nAssistant: {turn.Assistant}";
            if (size + entry.Length > HistoryLimit && kept.Count > 0) break;
            kept.Insert(0, entry);
            size += entry.Length;
        }
        return "Earlier in this conversation:\n\n" + string.Join("\n\n---\n\n", kept) + "\n\n---\n\nThe user now says:\n\n" + text;
    }

    public override async Task<StopReason> Prompt(IReadOnlyList<PromptBlock> blocks)
    {
        var text = PromptBlock.PlainText(blocks);
        string message;
        lock (_lock) message = Message(text, _history);
        var entry = ChatCatalog.Entry(Setup.Agent);
        IChatTransport transport;
        try { transport = _factory(new ChatLaunch(Setup.Executable, [.. entry.LaunchArguments(Setup), message], Setup.WorkingDirectory, entry.LaunchEnvironment(Setup))); }
        catch (ChatFailure) { throw; }
        catch (Exception e) { throw new ChatFailure(FailureKind.NotInstalled, e.Message); }
        lock (_lock) { _running = transport; _cancelled = false; }
        transport.CloseInput();
        Emit(new ChatEvent.Status(Loc.S("正在思考…")));
        var answer = new System.Text.StringBuilder();
        await foreach (var line in transport.Lines.ReadAllAsync())
        {
            var chunk = line + "\n";
            answer.Append(chunk);
            Emit(new ChatEvent.MessageChunk(AgentFailure.StripAnsi(chunk)));
        }
        bool cancelled;
        lock (_lock) { _running = null; cancelled = _cancelled; }
        if (cancelled)
        {
            Emit(new ChatEvent.TurnEnded(StopReason.Cancelled));
            return StopReason.Cancelled;
        }
        var reply = answer.ToString().Trim();
        if (reply.Length == 0) throw ChatFailures.Ended(transport.Diagnostics, Setup.Agent);
        lock (_lock) _history.Add(new HistoryTurn(text, reply));
        Emit(new ChatEvent.TurnEnded(StopReason.EndTurn));
        return StopReason.EndTurn;
    }

    public override Task Cancel()
    {
        IChatTransport? transport;
        lock (_lock) { _cancelled = true; transport = _running; }
        transport?.Terminate();
        return Task.CompletedTask;
    }

    public override Task Close() => Cancel();
}
