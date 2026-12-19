using System.Text.Json.Nodes;
using Folio.Core.Agent;
using Folio.Core.Translate.Services;

namespace Folio.Core.Chat;

// Port of macos/.../FolioChat/Drivers/ACPDriver.swift.

/// <summary>Shared by the drivers: the event handler and the agent's launch.</summary>
public abstract class ChatDriverBase(ChatSetup setup) : IChatDriver
{
    public event Action<ChatEvent>? Events;
    protected ChatSetup Setup { get; } = setup;
    protected void Emit(ChatEvent e) => Events?.Invoke(e);

    protected ChatLaunch Launch()
    {
        var entry = ChatCatalog.Entry(Setup.Agent);
        return new ChatLaunch(Setup.Executable, entry.LaunchArguments(Setup), Setup.WorkingDirectory, entry.LaunchEnvironment(Setup));
    }

    public abstract Task Start();
    public abstract Task<StopReason> Prompt(IReadOnlyList<PromptBlock> blocks);
    public abstract Task Cancel();
    public virtual Task Answer(string permissionId, PermissionAnswer answer) => Task.CompletedTask;
    public virtual Task<bool> SetOption(string id, string value) => Task.FromResult(false);
    public virtual Task<bool> SetTitle(string title) => Task.FromResult(false);
    public abstract Task Close();

    public const string LegacyModelId = "folio.model";
    public const string LegacyEffortId = "folio.effort";
}

/// <summary>Agent Client Protocol, version 1: initialize → session/new (or resume / load) → session/prompt, with
/// session/update notifications; the agent asks Folio for permission and to read files.</summary>
public sealed class AcpDriver : ChatDriverBase
{
    readonly IChatTransport _transport;
    readonly JsonRpcPeer _peer;
    readonly PermissionGate _gate;
    readonly object _lock = new();
    string? _sessionId;
    List<ConfigOption> _options = [];
    JsonNode? _models;
    bool _replaying, _closing, _userCancelled;
    JsonArray _authMethods = [];
    readonly Dictionary<string, ToolCall> _tools = [];

    public AcpDriver(ChatSetup setup, IChatTransport transport) : base(setup)
    {
        _transport = transport;
        _peer = new JsonRpcPeer(transport);
        _gate = new PermissionGate(setup.Access, Emit);
    }

    public static AcpDriver Create(ChatSetup setup)
    {
        var entry = ChatCatalog.Entry(setup.Agent);
        return new AcpDriver(setup, new ChatProcess(new ChatLaunch(setup.Executable, entry.LaunchArguments(setup), setup.WorkingDirectory, entry.LaunchEnvironment(setup))));
    }

    public override async Task Start()
    {
        _peer.Start(HandleRequest, HandleNotification, () =>
        {
            bool closing;
            lock (_lock) closing = _closing;
            if (!closing) Emit(new ChatEvent.Failed(ChatFailures.Ended(_transport.Diagnostics, Setup.Agent)));
            return Task.CompletedTask;
        });
        JsonNode? initialized;
        try
        {
            initialized = await _peer.Request("initialize", new JsonObject
            {
                ["protocolVersion"] = 1,
                ["clientCapabilities"] = new JsonObject { ["fs"] = new JsonObject { ["readTextFile"] = true, ["writeTextFile"] = false }, ["terminal"] = false },
                ["clientInfo"] = new JsonObject { ["name"] = "folio", ["title"] = "Folio", ["version"] = FolioVersion },
            });
        }
        catch (Exception e) { throw Failure(e); }
        _authMethods = initialized.At("authMethods") as JsonArray ?? [];
        var capabilities = initialized.At("agentCapabilities");
        _embedsFiles = capabilities.At("promptCapabilities").At("embeddedContext").Bool() == true;
        JsonNode Servers() => new JsonArray([.. Setup.McpServers.Select(s => (JsonNode)new JsonObject
        {
            ["name"] = s.Name, ["command"] = s.Command, ["args"] = new JsonArray([.. s.Arguments.Select(a => (JsonNode)JsonValue.Create(a))]),
            ["env"] = new JsonArray([.. s.Environment.OrderBy(p => p.Key).Select(p => (JsonNode)new JsonObject { ["name"] = p.Key, ["value"] = p.Value })]),
        })]);
        JsonNode? session = null;
        if (Setup.ResumeId is { } resume)
        {
            try
            {
                if (capabilities.At("sessionCapabilities").At("resume") != null)
                    session = await _peer.Request("session/resume", new JsonObject { ["sessionId"] = resume, ["cwd"] = Setup.WorkingDirectory, ["mcpServers"] = Servers() });
                else if (capabilities.At("loadSession").Bool() == true)
                {
                    lock (_lock) _replaying = true;
                    session = await _peer.Request("session/load", new JsonObject { ["sessionId"] = resume, ["cwd"] = Setup.WorkingDirectory, ["mcpServers"] = Servers() });
                    await _peer.Drain();
                }
            }
            catch { session = null; }
            finally { lock (_lock) _replaying = false; }
            if (session is JsonObject o && o["sessionId"] == null) o["sessionId"] = resume;
            else if (session != null && session is not JsonObject) session = new JsonObject { ["sessionId"] = resume };
        }
        if (session == null)
        {
            try { session = await _peer.Request("session/new", new JsonObject { ["cwd"] = Setup.WorkingDirectory, ["mcpServers"] = Servers() }); }
            catch (Exception e) { throw Failure(e); }
        }
        if (session.At("sessionId").Str() is not { } id) throw new ChatFailure(FailureKind.Crashed, Loc.S("智能体没有创建会话"), new FailureAction("retry"));
        lock (_lock) _sessionId = id;
        AbsorbOptions(session!);
        Emit(new ChatEvent.SessionStarted(id));
        foreach (var (category, wanted) in new[] { (OptionCategory.Model, Setup.Model), (OptionCategory.Effort, Setup.Effort) })
        {
            var option = _options.FirstOrDefault(o => o.Category == category);
            if (string.IsNullOrEmpty(wanted) || option == null || option.Current == wanted
                || (option.Choices.All(c => c.Value != wanted) && ModelAndLevel(wanted, option) == null)) continue;
            await SetOption(option.Id, wanted);
        }
    }

    /// <summary>The agent takes documents inside a message (embeddedContext).</summary>
    volatile bool _embedsFiles;
    bool Cancelled { get { lock (_lock) return _userCancelled; } }

    /// <summary>Documents: whole where the agent takes them in a message, else as links to their files.</summary>
    public static JsonArray Content(IReadOnlyList<PromptBlock> blocks, bool embedding) => new([.. blocks.Select(b => (JsonNode)(b switch
    {
        PromptBlock.Text t => new JsonObject { ["type"] = "text", ["text"] = t.Value },
        PromptBlock.File f when embedding && File.Exists(f.Path) => new JsonObject
        {
            ["type"] = "resource",
            ["resource"] = new JsonObject { ["uri"] = new Uri(f.Path).AbsoluteUri, ["mimeType"] = "application/pdf", ["blob"] = Convert.ToBase64String(File.ReadAllBytes(f.Path)) },
        },
        PromptBlock.File f => new JsonObject { ["type"] = "resource_link", ["uri"] = new Uri(f.Path).AbsoluteUri, ["name"] = f.Name, ["mimeType"] = "application/pdf" },
        PromptBlock.Image i => new JsonObject { ["type"] = "image", ["data"] = Convert.ToBase64String(i.Data), ["mimeType"] = i.MimeType },
        _ => new JsonObject(),
    }))]);

    public override async Task<StopReason> Prompt(IReadOnlyList<PromptBlock> blocks)
    {
        var id = _sessionId ?? throw new ChatFailure(FailureKind.Crashed, Loc.S("会话尚未建立"));
        var embeds = _embedsFiles && blocks.Any(b => b is PromptBlock.File);
        lock (_lock) _userCancelled = false;
        try
        {
            JsonNode? result;
            try { result = await _peer.Request("session/prompt", new JsonObject { ["sessionId"] = id, ["prompt"] = Content(blocks, embeds) }); }
            catch (Exception e) when (embeds && !Cancelled && Failure(e) is ChatFailure { Kind: FailureKind.Other })
            {
                // Its model refuses documents in a message: from its file then.
                _embedsFiles = false;
                result = await _peer.Request("session/prompt", new JsonObject { ["sessionId"] = id, ["prompt"] = Content(blocks, false) });
            }
            await _peer.Drain();
            var reason = StopReasonOf(result.At("stopReason").Str());
            // CodeBuddy ends every turn after a refused permission as "cancelled", answer and all.
            lock (_lock) if (reason == StopReason.Cancelled && !_userCancelled) reason = StopReason.EndTurn;
            Emit(new ChatEvent.TurnEnded(reason));
            return reason;
        }
        catch (Exception e)
        {
            await _peer.Drain();
            throw Failure(e);
        }
    }

    public static StopReason StopReasonOf(string? value) => value switch
    {
        "max_tokens" => StopReason.MaxTokens, "max_turn_requests" => StopReason.MaxTurns, "refusal" => StopReason.Refusal,
        "cancelled" => StopReason.Cancelled, _ => StopReason.EndTurn,
    };

    public override Task Cancel()
    {
        lock (_lock) _userCancelled = true;
        _gate.CancelAll();
        if (_sessionId is { } id) _peer.Notify("session/cancel", new JsonObject { ["sessionId"] = id });
        return Task.CompletedTask;
    }

    public override Task Answer(string permissionId, PermissionAnswer answer)
    {
        _gate.Answer(permissionId, answer);
        return Task.CompletedTask;
    }

    /// <summary>A model chosen by a name that says its level ("gemini-4-neon-high", as `agy models` lists them), for an agent
    /// whose options list the model and the level apart.</summary>
    public static (string Model, string Level)? ModelAndLevel(string name, ConfigOption option)
    {
        if (option.Category != OptionCategory.Model || option.Choices.Any(c => c.Value == name) || LocalAgents.EffortInModelName(name) is not { } level) return null;
        var model = name[..^(level.Length + 1)];
        return option.Choices.Any(c => c.Value == model) ? (model, level) : null;
    }

    public override async Task<bool> SetOption(string id, string value)
    {
        if (_sessionId is not { } session) return false;
        if (_options.FirstOrDefault(o => o.Id == id) is { } chosen && ModelAndLevel(value, chosen) is var (model, level))
        {
            if (!await SetOption(id, model)) return false;
            if (_options.FirstOrDefault(o => o.Category == OptionCategory.Effort) is { } effort) await SetOption(effort.Id, level);
            return true;
        }
        if (_options.Any(o => o.Id == id && id != LegacyModelId && id != LegacyEffortId))
        {
            try
            {
                var result = await _peer.Request("session/set_config_option", new JsonObject { ["sessionId"] = session, ["configId"] = id, ["value"] = value });
                if (result.At("configOptions") is JsonArray list) Publish(OptionsFrom(list)); else Update(id, value);
                return true;
            }
            catch { return false; }
        }
        if (id == LegacyModelId)
        {
            try { await _peer.Request("session/set_model", new JsonObject { ["sessionId"] = session, ["modelId"] = value }); }
            catch { return false; }
            if (_models != null) Publish(LegacyOptions(_models, value, _options)); else Update(id, value);
            return true;
        }
        return false;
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

    // Agent → Folio

    async Task<JsonNode?> HandleRequest(string method, JsonNode? parameters)
    {
        switch (method)
        {
            case "session/request_permission":
            {
                // The tool call's own updates (its kind and title) may still be on their way.
                await _peer.Drain();
                var raw = parameters.At("toolCall");
                var call = ToolCallOf(raw);
                lock (_lock)
                    if (_tools.TryGetValue(call.Id, out var known))
                        call = call with
                        {
                            Title = raw.At("title") == null ? known.Title : call.Title,
                            Kind = raw.At("kind") == null ? known.Kind : call.Kind,
                            Input = call.Input ?? known.Input,
                            Locations = call.Places.Count == 0 ? known.Locations : call.Locations,
                        };
                var options = parameters.At("options").Items().Select(o => o.At("optionId").Str() is { } id && PermissionOption.KindOf(o.At("kind").Str()) is { } kind
                    ? new PermissionOption(id, o.At("name").Str() ?? id, kind) : null).OfType<PermissionOption>().ToList();
                var answer = await _gate.Decide(new PermissionRequest(Guid.NewGuid().ToString(), call, options));
                return PermissionGate.Matching(answer, options) is { } option
                    ? new JsonObject { ["outcome"] = new JsonObject { ["outcome"] = "selected", ["optionId"] = option.Id } }
                    : new JsonObject { ["outcome"] = new JsonObject { ["outcome"] = "cancelled" } };
            }
            case "fs/read_text_file":
            {
                var path = parameters.At("path").Str() ?? throw new RpcError(-32602, "path is required");
                try
                {
                    var lines = File.ReadAllText(path).Split('\n');
                    int start = Math.Max(0, (parameters.At("line").Int() ?? 1) - 1);
                    int count = parameters.At("limit").Int() ?? lines.Length;
                    return new JsonObject { ["content"] = string.Join('\n', lines.Skip(start).Take(count)) };
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { throw new RpcError(-32002, $"cannot read {path}: {e.Message}"); }
            }
            default:
                throw RpcError.MethodNotFound;
        }
    }

    Task HandleNotification(string method, JsonNode? parameters)
    {
        bool replaying;
        lock (_lock) replaying = _replaying;
        if (method != "session/update" || replaying || parameters.At("update") is not { } update) return Task.CompletedTask;
        switch (update.At("sessionUpdate").Str())
        {
            case "agent_message_chunk":
                if (Text(update.At("content")) is { } text) Emit(new ChatEvent.MessageChunk(text));
                break;
            case "agent_thought_chunk":
                if (Text(update.At("content")) is { } thought) Emit(new ChatEvent.ThoughtChunk(thought));
                break;
            case "tool_call":
            {
                var call = ToolCallOf(update);
                lock (_lock) _tools[call.Id] = call;
                Emit(new ChatEvent.ToolStarted(call));
                break;
            }
            case "tool_call_update":
            {
                if (update.At("toolCallId").Str() is not { } id) break;
                var patch = new ToolCallPatch(id, update.At("title").Str(), update.At("kind").Str() is { } k ? ChatNames.Kind(k) : null,
                    ChatNames.Status(update.At("status").Str()), ToolInput.Summary(update.At("rawInput")), Output(update),
                    update.At("locations") is JsonArray places ? places.Select(p => p.At("path").Str()).OfType<string>().ToList() : null);
                lock (_lock) _tools[id] = patch.AppliedTo(_tools.TryGetValue(id, out var known) ? known : new ToolCall(id, patch.Title ?? ""));
                Emit(new ChatEvent.ToolUpdated(patch));
                break;
            }
            case "plan":
                Emit(new ChatEvent.Plan(update.At("entries").Items().Where(e => e.At("content").Str() != null)
                    .Select(e => new PlanEntry(e.At("content").Str()!, e.At("status").Str() ?? "pending")).ToList()));
                break;
            case "available_commands_update":
                Emit(new ChatEvent.Commands(update.At("availableCommands").Items().Where(c => c.At("name").Str() != null)
                    .Select(c => new ChatCommand(c.At("name").Str()!, c.At("description").Str() ?? "", c.At("input").At("hint").Str())).ToList()));
                break;
            case "config_option_update":
                if (update.At("configOptions") is JsonArray list)
                    Publish([.. OptionsFrom(list), .. _options.Where(o => o.Id is LegacyModelId or LegacyEffortId)]);
                break;
            case "current_mode_update":
                if (update.At("currentModeId").Str() is { } mode && _options.FirstOrDefault(o => o.Category == OptionCategory.Mode) is { } option) Update(option.Id, mode);
                break;
            case "usage_update":
                Emit(new ChatEvent.Usage(new ChatUsage(ContextUsed: update.At("used").Int(), ContextSize: update.At("size").Int())));
                break;
        }
        return Task.CompletedTask;
    }

    // Options

    void AbsorbOptions(JsonNode session)
    {
        var options = OptionsFrom(session.At("configOptions") as JsonArray ?? []);
        if (session.At("modes") is { } modes && options.All(o => o.Category != OptionCategory.Mode) && modes.At("availableModes") is JsonArray { Count: > 0 } available)
            options.Add(new ConfigOption("mode", "Mode", OptionCategory.Mode, modes.At("currentModeId").Str(),
                available.Where(m => m.At("id").Str() != null).Select(m => new OptionChoice(m.At("id").Str()!, m.At("name").Str() ?? m.At("id").Str()!, m.At("description").Str())).ToList()));
        if (session.At("models") is { } models && options.All(o => o.Category != OptionCategory.Model))
        {
            _models = models.DeepClone();
            options = LegacyOptions(models, models.At("currentModelId").Str() ?? Setup.Model, options);
        }
        Publish(options);
    }

    public static List<ConfigOption> LegacyOptions(JsonNode models, string? current, IEnumerable<ConfigOption> keeping)
    {
        var result = keeping.Where(o => o.Id is not (LegacyModelId or LegacyEffortId)).ToList();
        var available = models.At("availableModels").Items();
        if (available.Count == 0) return result;
        result.Add(new ConfigOption(LegacyModelId, "Model", OptionCategory.Model, current,
            available.Where(m => m.At("modelId").Str() != null).Select(m => new OptionChoice(m.At("modelId").Str()!, m.At("name").Str() ?? m.At("modelId").Str()!, m.At("description").Str(),
                (m.At("_meta").At("effortOptions") ?? m.At("_meta").At("reasoningEfforts")) is JsonArray listed ? listed.Select(l => l.At("value").Str()).OfType<string>().ToList() : null)).ToList()));
        var chosen = available.FirstOrDefault(m => m.At("modelId").Str() == current);
        var levels = chosen.At("_meta").At("effortOptions") as JsonArray ?? chosen.At("_meta").At("reasoningEfforts") as JsonArray ?? [];
        if (levels.Count > 0)
        {
            var preset = levels.FirstOrDefault(l => l.At("default").Bool() == true).At("value").Str() ?? chosen.At("_meta").At("reasoningEffort").Str();
            result.Add(new ConfigOption(LegacyEffortId, "Effort", OptionCategory.Effort, preset,
                levels.Where(l => l.At("value").Str() != null).Select(l => new OptionChoice(l.At("value").Str()!, l.At("name").Str() ?? l.At("label").Str() ?? l.At("value").Str()!)).ToList()));
        }
        return result;
    }

    public static List<ConfigOption> OptionsFrom(JsonArray list) => list.Where(o => o.At("id").Str() != null && (o.At("type").Str() ?? "select") == "select").Select(o =>
    {
        var category = o.At("category").Str() switch
        {
            "model" => OptionCategory.Model,
            "thought_level" or "effort" or "reasoning" or "reasoning_effort" => OptionCategory.Effort,
            "mode" => OptionCategory.Mode,
            _ => OptionCategory.Other,
        };
        var flat = o.At("options").Items().SelectMany(x => x.At("options") is JsonArray group ? group.ToList() : [x]);
        return new ConfigOption(o.At("id").Str()!, o.At("name").Str() ?? o.At("id").Str()!, category, o.At("currentValue").Str(),
            flat.Where(c => c.At("value").Str() != null).Select(c => new OptionChoice(c.At("value").Str()!, c.At("name").Str() ?? c.At("value").Str()!, c.At("description").Str())).ToList());
    }).ToList();

    void Publish(List<ConfigOption> options)
    {
        lock (_lock) _options = options;
        Emit(new ChatEvent.Options(options));
    }

    void Update(string id, string value)
    {
        List<ConfigOption> options;
        lock (_lock) options = [.. _options.Select(o => o.Id == id ? o with { Current = value } : o)];
        Publish(options);
    }

    // Reading updates

    public static string? Text(JsonNode? content)
    {
        if (content == null) return null;
        if (content.At("type").Str() == "text") return content.At("text").Str();
        if (content is JsonArray array) return string.Concat(array.Select(Text));
        return null;
    }

    public static ToolCall ToolCallOf(JsonNode? value) => new(
        value.At("toolCallId").Str() ?? Guid.NewGuid().ToString(), value.At("title").Str() ?? "",
        ChatNames.Kind(value.At("kind").Str()), ChatNames.Status(value.At("status").Str()) ?? ToolStatus.Pending,
        ToolInput.Summary(value.At("rawInput")), ToolCall.Shortened(Output(value)),
        value.At("locations").Items().Select(p => p.At("path").Str()).OfType<string>().ToList());

    public static string? Output(JsonNode? value)
    {
        var parts = new List<string>();
        foreach (var item in value.At("content").Items())
        {
            switch (item.At("type").Str())
            {
                case "content": if (Text(item.At("content")) is { } t) parts.Add(t); break;
                case "diff": if (item.At("path").Str() is { } p) parts.Add("± " + p); break;
            }
        }
        if (parts.Count == 0 && value.At("rawOutput") is { } raw) parts.Add(raw.Str() ?? raw.At("output").Str() ?? Json.Encode(raw));
        var text = string.Join("\n", parts);
        return text.Length == 0 ? null : text;
    }

    Exception Failure(Exception error)
    {
        if (error is ChatFailure failure) return failure;
        if (error is RpcError { IsClosed: true }) return ChatFailures.Ended(_transport.Diagnostics, Setup.Agent);
        var text = error is RpcError rpc ? rpc.Description : error.Message;
        // An agent that offers to set itself up in a terminal (hermes acp --setup) says how.
        var terminal = _authMethods.FirstOrDefault(m => m.At("type").Str() == "terminal");
        List<string>? login = terminal == null ? null : [Setup.Agent.Command(), .. ChatCatalog.Entry(Setup.Agent).LaunchArguments(Setup), .. terminal.At("args").StringList()];
        var result = ChatFailures.From(text, Setup.Agent, login);
        if (error is RpcError { Code: -32000 } && result.Kind == FailureKind.Other) result = ChatFailures.From("authentication required: " + text, Setup.Agent, login);
        return result;
    }

    public static string FolioVersion => typeof(AcpDriver).Assembly.GetName().Version?.ToString(3) ?? "1.7";
}
