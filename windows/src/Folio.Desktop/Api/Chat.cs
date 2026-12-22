using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text.Json;
using System.Text.Json.Nodes;
using Folio.Core;
using Folio.Core.Agent;
using Folio.Core.Chat;
using Folio.Core.Translate.Services;
using static Folio.Core.Connector.ConnectorProtocol;

namespace Folio.App;

/// <summary>The reading chat (CHAT-01…21) on Windows. There is one chat at a time, and every 对话 panel — the library's and
/// each reader's, in every window — shows it: the same session, the same text in the message box (as the Mac's ChatDesk).
/// Changes go to all pages as "chat.state", "chat.message" and "chat.box" events. The page renders them with the transcript
/// shared with macOS (shared/agent-chat).</summary>
public static partial class Api
{
    /// <summary>What probed agents offer, read once per run.</summary>
    static readonly System.Collections.Concurrent.ConcurrentDictionary<LocalAgent, IReadOnlyList<ConfigOption>> Probed = new();

    /// <summary>The chat every panel shows.</summary>
    static ChatSession? _chat;
    static Action<ChatSession, ChatMessage?>? _chatListener;
    /// <summary>What is being written, and the selections waiting with it.</summary>
    static string _draft = "";
    static JsonArray _quotes = [];

    static List<LocalAgent>? _chatAgents;
    static Task? _searchingChatAgents;
    static ReaderChannelServer? _channel;

    static string ChatsFolder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Folio", "Chats");
    static JsonObject SkillsState() => new()
    {
        ["builtIn"] = new JsonArray([.. ReadingSkills.All.Select(k => (JsonNode)new JsonObject { ["id"] = k.Id, ["name"] = k.Action is { } action ? Loc.S(action) : k.Id })]),
        // What was added together, as on the Mac (SkillSettings.swift): a pack each, its skills inside.
        ["packs"] = new JsonArray([.. ChatSkillLibrary.Packs(SkillsFolder).Select(p => (JsonNode)new JsonObject
        {
            ["id"] = p.Pack.Id, ["title"] = p.Pack.Title, ["link"] = p.Pack.Link,
            ["repository"] = p.Pack.Link is { } link && SkillRepository.Link.TryParse(link) is { } parsed ? $"{parsed.Host}/{parsed.Name}" : null,
            ["home"] = p.Pack.Link is { } l && SkillRepository.Link.TryParse(l) is { } h ? h.Home : null,
            ["skills"] = new JsonArray([.. p.Skills.Select(k => (JsonNode)new JsonObject { ["id"] = k.Id, ["name"] = k.Name, ["description"] = k.Description, ["folder"] = k.Folder })]),
        })]),
    };

    /// <summary>Repositories fetched for the 添加技能 window, until the user adds from one or goes back.</summary>
    static readonly System.Collections.Concurrent.ConcurrentDictionary<string, SkillRepository.Checkout> Checkouts = new();
    static readonly System.Collections.Concurrent.ConcurrentDictionary<string, CancellationTokenSource> Fetching = new();

    static void Discard(string token)
    {
        if (Checkouts.TryRemove(token, out var checkout)) checkout.Discard();
        if (Fetching.TryRemove(token, out var cancel)) cancel.Cancel();
    }

    static JsonObject MemoryState()
    {
        var memory = AgentMemory.Standard();
        return new JsonObject { ["rules"] = memory.Text(MemoryDocument.Rules), ["memory"] = memory.Text(MemoryDocument.Memory) };
    }

    static string AdaptersFolder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Folio", "Adapters");
    /// <summary>The user's own skills, imported (CHAT-19).</summary>
    static string SkillsFolder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Folio", "Skills");
    static HashSet<string> DisabledSkills => ChatSetting("chatDisabledSkills").Split(',', StringSplitOptions.RemoveEmptyEntries).ToHashSet();

    static string ChatSetting(string key, string fallback = "") => M.Settings.Raw(key)?.ToString() is { Length: > 0 } v ? v : fallback;
    static Dictionary<string, string> ChatTable(string key) =>
        M.Settings.Raw(key) is JsonObject o ? o.Where(p => p.Value.Str() != null).ToDictionary(p => p.Key, p => p.Value.Str()!) : [];

    static ChatEnvironment ChatEnvironmentNow()
    {
        _channel ??= new ReaderChannelServer();
        _channel.Start();
        var paths = new Dictionary<LocalAgent, string>();
        foreach (var agent in LocalAgents.All)
            if (M.Settings.TranslationFields.GetValueOrDefault(agent.ServiceId()) is { } fields
                && fields.FirstOrDefault(f => f.Key.EndsWith("-path") && f.Value.Length > 0) is { Value: { } path }) paths[agent] = path;
        var tools = new Dictionary<string, string> { ["FOLIO_LIBRARY"] = M.Library.Root };
        if (_channel.Endpoint is { } endpoint) { tools[ReaderChannel.PortVariable] = endpoint.Port.ToString(); tools[ReaderChannel.TokenVariable] = endpoint.Token; }
        var cli = Path.Combine(AppContext.BaseDirectory, "folio-cli.exe");
        // A folder of skills chosen before Folio kept its own (CHAT-19): its skills move in once.
        if (ChatSetting("chatSkillsFolder") is { Length: > 0 } legacy)
        {
            try { ChatSkillLibrary.Import(legacy, SkillsFolder); } catch (Exception) { }
            M.Settings.SetRaw("chatSkillsFolder", JsonValue.Create(""));
        }
        var disabled = DisabledSkills;
        var own = ChatSkillLibrary.List(SkillsFolder).Where(k => !disabled.Contains(k.Id)).Select(k => k.Folder).ToList();
        return new ChatEnvironment(ChatsFolder)
        {
            FolioCli = File.Exists(cli) ? cli : null, ToolEnvironment = tools,
            Access = ChatSetting("chatAccess", "full") switch { "followAgent" => ChatAccess.FollowAgent, "readOnly" => ChatAccess.ReadOnly, _ => ChatAccess.Full },
            Language = ChatSetting("chatLanguage"), CustomSkills = own, DisabledSkills = disabled, CustomPaths = paths, AdaptersFolder = AdaptersFolder,
            Memory = AgentMemory.Standard(), MemoryUpdates = M.Settings.AgentMemoryUpdates,
        };
    }

    static Task SearchAgents() => _searchingChatAgents ??= Task.Run(() =>
    {
        _chatAgents = LocalAgents.Installed();
        _searchingChatAgents = null;
    });

    static LocalAgent? DefaultAgent()
    {
        if (Offered() is not { Count: > 0 } installed) return null;
        return Enum.TryParse<LocalAgent>(ChatSetting("chatAgent"), true, out var chosen) && installed.Contains(chosen) ? chosen : installed[0];
    }

    /// <summary>The agents the chat offers: those found, less the ones turned off in 设置 ▸ AI ▸ 阅读对话 (all of them
    /// if every one is off).</summary>
    static List<LocalAgent> Offered()
    {
        var installed = _chatAgents ?? [];
        var hidden = ChatSetting("chatHiddenAgents").Split(',', StringSplitOptions.RemoveEmptyEntries).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var shown = installed.Where(a => !hidden.Contains(ChatSession.AgentName(a))).ToList();
        return shown.Count > 0 ? shown : installed;
    }

    static object AgentInfo(LocalAgent agent) => new
    {
        id = ChatSession.AgentName(agent), serviceId = agent.ServiceId(),
        name = TranslationServiceCatalog.Service(agent.ServiceId())?.DisplayName ?? agent.Command(),
        effortLevels = agent.EffortLevels(),
    };

    static ChatSession Chat => _chat ?? Show(NewSession());

    /// <summary>Starts with no paper, wherever it is opened: the one being read is offered by its reader, never added by
    /// itself (CHAT-21).</summary>
    static ChatSession NewSession()
    {
        var agent = DefaultAgent() ?? LocalAgent.Claude;
        var name = ChatSession.AgentName(agent);
        return new ChatSession(M.Library, ChatEnvironmentNow(), agent, ChatTable("chatModels").GetValueOrDefault(name), ChatTable("chatEfforts").GetValueOrDefault(name), []);
    }

    /// <summary>The chat with this id while its agent may be at work: the one shown, or one left while it was answering.</summary>
    static ChatSession? Live(string conversationId)
    {
        Finishing.RemoveAll(s => !s.IsRunning);
        return _chat?.Conversation.Id == conversationId ? _chat : Finishing.FirstOrDefault(s => s.Conversation.Id == conversationId);
    }

    /// <summary>Chats left for another while they were answering: they finish (and are kept) before their agent ends.</summary>
    static readonly List<ChatSession> Finishing = [];

    /// <summary>Another chat, in every panel.</summary>
    static ChatSession Show(ChatSession session)
    {
        if (ReferenceEquals(session, _chat)) return session;
        session.Keep();
        Finishing.Remove(session);
        var old = _chat;
        // Messages that still wait in the chat being left, with no answer under way to send them after: back into the
        // message box, their selections with them.
        List<ChatSession.Request> waiting = old is { IsRunning: false } ? old.Queue.Where(r => r.Display == null).ToList() : [];
        if (old != null)
        {
            old.Changed -= _chatListener;
            if (old.IsRunning) Finishing.Add(old);
            old.Release().Fire();
        }
        _chat = session;
        // Streamed text arrives many times a second: the pages get each message at most every 50 ms.
        // The rest of its state (small: without the messages) once however many changes come together, after the messages
        // that go before it.
        var pending = new List<string>();
        bool scheduled = false, stateScheduled = false;
        void SendMessages()
        {
            var ids = pending.ToList();
            pending.Clear();
            if (!ReferenceEquals(_chat, session)) return;
            foreach (var id in ids)
                if (session.TranscriptJson(id, ErrorAction) is { } message) App.EmitToDocuments("chat.message", new { message });
        }
        _chatListener = (_, message) => App.Ui.TryEnqueue(() =>
        {
            if (!ReferenceEquals(_chat, session)) return;
            if (message == null)
            {
                if (stateScheduled) return;
                stateScheduled = true;
                App.Ui.TryEnqueue(() => { stateScheduled = false; SendMessages(); if (ReferenceEquals(_chat, session)) EmitChatState(false); });
                return;
            }
            if (!pending.Contains(message.Id)) pending.Add(message.Id);
            if (scheduled) return;
            scheduled = true;
            Task.Delay(50).ContinueWith(_ => App.Ui.TryEnqueue(() => { scheduled = false; SendMessages(); }));
        });
        session.Changed += _chatListener;
        // The selections waited for the chat that was left; the text being written stays.
        if (old != null && (_quotes.Count > 0 || waiting.Count > 0)) { _quotes = []; ToBox(waiting); }
        if (old != null) EmitChatState(true);
        return session;
    }

    /// <summary>What a chat says of itself; its messages only when the pages do not have them (another chat).</summary>
    static void EmitChatState(bool messages) => App.EmitToDocuments("chat.state", new { state = ChatState(Chat, messages) });

    /// <summary>Messages that waited, back in the message box after what is written there.</summary>
    static void ToBox(IEnumerable<ChatSession.Request> requests)
    {
        foreach (var request in requests)
        {
            if (request.Text.Length > 0) _draft = _draft.Trim().Length == 0 ? request.Text : _draft + (_draft.EndsWith('\n') ? "" : "\n") + request.Text;
            foreach (var q in request.Quotes) _quotes.Add(new JsonObject { ["text"] = q.Ref, ["label"] = q.Label, ["page"] = q.Page, ["item"] = q.ItemId });
        }
        EmitChatBox(null);
    }
    /// <summary>The message box as it is now, for every panel but the one it was written in.</summary>
    static void EmitChatBox(string? from) => App.EmitToDocuments("chat.box", new { from, draft = _draft, quotes = _quotes });

    static string? ErrorAction(FailureKind kind) => kind switch
    {
        FailureKind.NeedsSetup => "login",
        FailureKind.NotInstalled => "settings",
        FailureKind.RateLimited or FailureKind.Crashed or FailureKind.Empty or FailureKind.Other => "retry",
        _ => null,
    };

    /// <summary>Papers the chat reads: its papers, and those of its groups and tags.</summary>
    static int PaperCount(ChatSession s)
    {
        var snapshot = M.Snapshot;
        var ids = new HashSet<string>();
        foreach (var c in s.Context)
        {
            if (c.Kind == "item") ids.Add(c.Ref);
            else if (c.Kind == "group") foreach (var g in snapshot.GroupAndDescendants(c.Ref)) ids.UnionWith(snapshot.GroupItems.GetValueOrDefault(g) ?? []);
            else if (c.Kind == "tag") ids.UnionWith(snapshot.TagItems.GetValueOrDefault(c.Ref) ?? []);
        }
        return ids.Count;
    }

    static JsonObject ChatState(ChatSession s, bool messages)
    {
        var state = ChatState(s);
        if (messages) state["messages"] = new JsonArray([.. s.TranscriptJson(ErrorAction)]);
        return state;
    }

    static JsonObject ChatState(ChatSession s) => new()
    {
        ["conversation"] = new JsonObject { ["id"] = s.Conversation.Id, ["title"] = s.Conversation.Title, ["agent"] = s.Conversation.Agent,
                                           ["model"] = s.Conversation.Model, ["effort"] = s.Conversation.Effort, ["sessionId"] = s.Conversation.SessionId },
        ["context"] = new JsonArray([.. s.Context.Select(c => (JsonNode)new JsonObject { ["id"] = c.Id, ["kind"] = c.Kind, ["ref"] = c.Ref, ["label"] = c.Label, ["page"] = c.Page })]),
        // Asked while an answer is being written: they wait for it.
        ["queue"] = new JsonArray([.. s.Queue.Select(r => (JsonNode)new JsonObject
        {
            ["id"] = r.Id, ["text"] = r.Display ?? (r.Text.Length > 0 ? r.Text : r.Quotes[0].Ref), ["editable"] = r.Display == null,
        })]),
        ["contextUsage"] = s.ContextUsage is { } usage ? new JsonObject { ["used"] = usage.Used, ["size"] = usage.Size } : null,
        ["options"] = new JsonArray([.. s.Options.Select(o => (JsonNode)new JsonObject
        {
            ["id"] = o.Id, ["name"] = o.Name, ["category"] = o.Category.ToString().ToLowerInvariant(), ["current"] = o.Current,
            ["choices"] = new JsonArray([.. o.Choices.Select(c => (JsonNode)new JsonObject { ["value"] = c.Value, ["name"] = c.Name, ["description"] = c.Description })]),
        })]),
        ["commands"] = new JsonArray([.. s.Commands.Select(c => (JsonNode)new JsonObject { ["name"] = c.Name, ["description"] = c.Description, ["hint"] = c.Hint })]),
        ["papers"] = new JsonArray([.. s.Papers.Select(p => (JsonNode)new JsonObject { ["label"] = p.Label, ["itemId"] = p.ItemId, ["title"] = p.Title })]),
        ["pending"] = s.Pending is { } next ? new JsonObject { ["agent"] = ChatSession.AgentName(next.Agent), ["model"] = next.Model, ["effort"] = next.Effort } : null,
        ["isRunning"] = s.IsRunning, ["isConnecting"] = s.IsConnecting, ["status"] = s.Status, ["isStarted"] = s.IsStarted,
        ["canContinue"] = s.TerminalCommand() != null,
        // Other agents answered too: the agent's own session has only its part.
        ["agents"] = new JsonArray([.. s.Agents.Select(x => (JsonNode)x)]),
        ["actions"] = new JsonArray([.. ReadingSkills.Offered(PaperCount(s), DisabledSkills).Select(k => (JsonNode)new JsonObject { ["id"] = k.Id, ["name"] = Loc.S(k.Action!) })]),
    };

    static List<object> Summaries(IEnumerable<ChatConversationSummary> list) => list.Select(s => (object)new
    {
        id = s.Conversation.Id, title = s.Conversation.Title, agent = s.Conversation.Agent, model = s.Conversation.Model, modified = Ms(s.Conversation.DateModified),
        papers = s.Context.Where(c => c.Kind == "item").Select(c => c.Label).ToList(),
        agents = s.Agents,
        // Still writing an answer (shown now, or left while it did).
        answering = Live(s.Conversation.Id)?.IsRunning == true,
    }).ToList();

    static void InstallChat()
    {
        Bridge.OnAsync("chat.agents", async a =>
        {
            if (_chatAgents == null || a.Bool("refresh")) { if (a.Bool("refresh")) _searchingChatAgents = null; await SearchAgents(); }
            // Settings list every agent found (all: true), the chat only those it offers.
            return (object?)new { agents = (a.Bool("all") ? _chatAgents! : Offered()).Select(AgentInfo).ToList(), defaultAgent = DefaultAgent() is { } d ? ChatSession.AgentName(d) : null };
        });
        // A panel appeared: the chat as it is, with what is being written to it.
        Bridge.OnAsync("chat.open", async a =>
        {
            if (_chatAgents == null) await SearchAgents();
            return (object?)new { state = ChatState(Chat, true), agents = Offered().Select(AgentInfo).ToList(), draft = _draft, quotes = _quotes };
        });
        // The message box changed in one panel: the others follow.
        Bridge.On("chat.box", a =>
        {
            _draft = a.Str("draft");
            _quotes = JsonNode.Parse(a.Raw("quotes").GetRawText()) as JsonArray ?? [];
            EmitChatBox(a.Str("from"));
            return null;
        });
        Bridge.On("chat.new", _ => { Show(NewSession()); return null; });
        Bridge.On("chat.load", a =>
        {
            var record = M.Library.ChatConversation(a.Str("id")) ?? throw new InvalidOperationException("Chat not found");
            Show(Live(record.Id) ?? new ChatSession(M.Library, ChatEnvironmentNow(), record));
            return null;
        });
        Bridge.On("chat.history", a => new
        {
            paper = a.OptStr("item") is { } item ? Summaries(M.Library.ChatConversationsAbout(item)) : [],
            all = Summaries(M.Library.ChatConversations(a.OptStr("query"))),
        });
        Bridge.On("chat.delete", a =>
        {
            var id = a.Str("id");
            // Answering (here, elsewhere or in the background): it stops, and nothing more of it is written.
            Live(id)?.Discard().Fire();
            if (_chat?.Conversation.Id == id) Show(NewSession());
            M.Library.DeleteChatConversation(id);
            try { Directory.Delete(Path.Combine(ChatsFolder, id), true); } catch { }
            return null;
        });
        // Boxes the user adjusted on a figure tour's canvas, kept with the chat (a file in its working folder), by figure:
        // with `manual` they are saved, without it they are read.
        Bridge.On("chat.figureEdits", a =>
        {
            var file = Path.Combine(Chat.Workspace.Folder, ".figure-boxes.json");
            JsonObject edits;
            try { edits = File.Exists(file) && JsonNode.Parse(File.ReadAllText(file)) is JsonObject read ? read : new JsonObject(); }
            catch { edits = new JsonObject(); }
            var id = a.Str("id");
            if (a.Raw("manual").ValueKind == JsonValueKind.Undefined) return (object?)new { manual = edits[id]?.DeepClone() };
            edits[id] = JsonNode.Parse(a.Raw("manual").GetRawText());
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            File.WriteAllText(file, edits.ToJsonString());
            return null;
        });
        Bridge.On("chat.rename", a =>
        {
            if (Live(a.Str("id")) is { } open) open.Rename(a.Str("title"));
            else M.Library.RenameChatConversation(a.Str("id"), a.Str("title"));
            return null;
        });
        Bridge.On("chat.send", a =>
        {
            var quotes = a.Raw("quotes").ValueKind == JsonValueKind.Array
                ? a.Raw("quotes").EnumerateArray().Select(q => new ChatContextItem("selection", q.GetProperty("text").GetString()!, q.TryGetProperty("label", out var l) ? l.GetString() ?? "" : "",
                    q.TryGetProperty("page", out var p) && p.ValueKind == JsonValueKind.Number ? p.GetInt32() : null,
                    // The paper it was selected in.
                    q.TryGetProperty("item", out var i) ? i.GetString() : null)).ToList()
                : [];
            Chat.Send(a.Str("text"), quotes).Fire();
            return null;
        });
        Bridge.On("chat.run", a =>
        {
            if (ReadingSkills.All.FirstOrDefault(s => s.Id == a.Str("skill")) is { } skill) Chat.Run(skill).Fire();
            return null;
        });
        Bridge.OnAsync("chat.cancel", a => Chat.Cancel());
        Bridge.On("chat.retry", _ => { Chat.Retry().Fire(); return null; });
        // One that waits for the answer being written: sent now, taken back, or changed (in the message box).
        Bridge.On("chat.sendNow", a => { Chat.SendNow(a.Str("id")).Fire(); return null; });
        Bridge.On("chat.unqueue", a =>
        {
            if (Chat.Unqueue(a.Str("id")) is { } request && a.Bool("edit")) ToBox([request]);
            return null;
        });
        // The 对话 tab is showing: the agent starts ahead of the first message, so the pickers list its own models.
        Bridge.On("chat.connect", a =>
        {
            _ = Chat.Connect();
            return null;
        });
        // The models an agent lists itself (some ask their service and take seconds), before its session reports them.
        Bridge.OnAsync("chat.models", async a =>
        {
            // An agent's models, each with the thinking levels it states for it: what a probe of the agent reports
            // (ChatProbe), DeepSeek Harness's own list, else the names Folio reads from its configuration.
            if (!Enum.TryParse<LocalAgent>(a.Str("agent"), true, out var agent)) return (object?)new List<OptionChoice>();
            var executable = await Task.Run(() => agent.Locate());
            if (agent == LocalAgent.Deepseek) return ChatCatalog.DeepseekModels.Select(m => new OptionChoice(m.Model, m.Model, null, m.Levels)).ToList();
            if (ChatProbe.Probed.Contains(agent))
            {
                var probed = Probed.TryGetValue(agent, out var known) ? known : await ChatProbe.Options(agent, executable);
                if (probed?.FirstOrDefault(o => o.Category == OptionCategory.Model) is { Choices.Count: > 0 } listed)
                {
                    Probed[agent] = probed;
                    return listed.Choices;
                }
            }
            var models = await AgentModels.Models(agent, executable);
            if (models.Count == 0 && executable != null)
            {
                await Task.Delay(2000);
                models = await AgentModels.Models(agent, executable);
            }
            return models.Select(m => new OptionChoice(m, m)).ToList();
        });
        Bridge.OnAsync("chat.answer", a => Chat.Answer(a.Str("id"), a.Str("answer") switch
        {
            "allow_once" => PermissionAnswer.AllowOnce, "allow_for_chat" => PermissionAnswer.AllowForChat, _ => PermissionAnswer.Reject,
        }));
        Bridge.OnAsync("chat.choose", async a =>
        {
            var chat = Chat;
            var category = a.Str("category") == "model" ? OptionCategory.Model : OptionCategory.Effort;
            var setting = category == OptionCategory.Model ? "chatModels" : "chatEfforts";
            var table = ChatTable(setting);
            table[chat.Conversation.Agent] = a.Str("value");
            M.Settings.SetRaw(setting, JsonSerializer.SerializeToNode(table));
            await chat.Choose(category, a.Str("value"));
        });
        // 设置 ▸ AI ▸ 阅读对话 ▸ 技能 (CHAT-19): Folio's skills and the user's own, which are on, import and removal.
        Bridge.On("chat.skills", _ => SkillsState());
        // 添加技能: folders (chosen or dropped), or a repository's address — fetched, then the skills chosen from it.
        Bridge.On("chat.addSkillFolders", a =>
        {
            var added = new JsonArray();
            try
            {
                foreach (var path in a.Strs("paths").Concat(a.DroppedPaths))
                    foreach (var id in ChatSkillLibrary.AddFolder(path, SkillsFolder).Skills) added.Add(id);
            }
            catch (ChatSkillLibrary.NoSkillException) { return new JsonObject { ["error"] = Loc.S("这里没有技能：技能是一个含有 SKILL.md 的文件夹"), ["added"] = added, ["state"] = SkillsState() }; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return new JsonObject { ["error"] = e.Message, ["added"] = added, ["state"] = SkillsState() }; }
            return new JsonObject { ["added"] = added, ["state"] = SkillsState() };
        });
        Bridge.OnAsync("chat.fetchSkills", async a =>
        {
            var token = a.Str("token");
            var cancel = new CancellationTokenSource();
            Fetching[token] = cancel;
            try
            {
                var checkout = await Task.Run(() => SkillRepository.Fetch(a.Str("address"), cancel.Token));
                if (!Fetching.TryRemove(token, out _)) { checkout.Discard(); return null; }
                Checkouts[token] = checkout;
                var there = ChatSkillLibrary.List(SkillsFolder).Select(k => k.Id).ToHashSet();
                return new JsonObject
                {
                    ["title"] = checkout.Link.Title,
                    ["skills"] = new JsonArray([.. checkout.Skills.Select(k => (JsonNode)new JsonObject
                    {
                        ["id"] = k.Id, ["name"] = k.Name, ["description"] = k.Description, ["hasPrograms"] = k.HasPrograms, ["isThere"] = there.Contains(k.Id),
                    })]),
                };
            }
            catch (OperationCanceledException) { return null; }
            catch (SkillRepository.Failure e) { Fetching.TryRemove(token, out _); return new JsonObject { ["error"] = e.Message }; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Fetching.TryRemove(token, out _); return new JsonObject { ["error"] = Loc.S("无法下载：%@", e.Message) }; }
        });
        Bridge.On("chat.discardFetch", a => { Discard(a.Str("token")); return null; });
        Bridge.On("chat.addFoundSkills", a =>
        {
            if (!Checkouts.TryGetValue(a.Str("token"), out var checkout)) return new JsonObject { ["error"] = Loc.S("找不到这个仓库，或者它不是公开的") };
            var ids = a.Strs("ids").ToHashSet();
            try
            {
                var found = checkout.Skills.Where(k => ids.Contains(k.Id)).ToList();
                ChatSkillLibrary.AddFound(found, checkout, SkillsFolder);
                Discard(a.Str("token"));
                return new JsonObject { ["added"] = new JsonArray([.. found.Select(k => (JsonNode)k.Id)]), ["state"] = SkillsState() };
            }
            catch (Exception e) when (e is ChatSkillLibrary.NoSkillException or IOException or UnauthorizedAccessException) { return new JsonObject { ["error"] = e.Message }; }
        });
        Bridge.OnAsync("chat.updateSkillPack", async a =>
        {
            if (ChatSkillLibrary.Packs(SkillsFolder).FirstOrDefault(p => p.Pack.Id == a.Str("id")).Pack is not { Link: { } link } pack) return null;
            try
            {
                var checkout = await Task.Run(() => SkillRepository.Fetch(link));
                try
                {
                    var changed = ChatSkillLibrary.Update(pack, checkout, SkillsFolder);
                    return new JsonObject { ["text"] = changed.Count == 0 ? Loc.S("已是最新") : Loc.S("已更新 %@", string.Join(Loc.S("、"), changed)), ["state"] = SkillsState() };
                }
                finally { checkout.Discard(); }
            }
            catch (Exception e) when (e is SkillRepository.Failure or IOException or UnauthorizedAccessException) { return new JsonObject { ["error"] = e.Message }; }
        });
        Bridge.On("chat.removeSkillPack", a =>
        {
            if (ChatSkillLibrary.Packs(SkillsFolder).FirstOrDefault(p => p.Pack.Id == a.Str("id")).Pack is { } pack) ChatSkillLibrary.RemovePack(pack, SkillsFolder);
            return SkillsState();
        });
        Bridge.On("chat.revealSkills", _ => { Directory.CreateDirectory(SkillsFolder); Shell.OpenPath(SkillsFolder); return null; });
        // 设置 ▸ 智能体 ▸ 记忆与规则: what all agents share (the page asks again every second: an agent may write it at any time).
        Bridge.On("memory.get", _ => MemoryState());
        Bridge.On("memory.save", a => JsonValue.Create(AgentMemory.Standard().Save(a.Str("text"), a.Str("shown"), a.Str("document") == "rules" ? MemoryDocument.Rules : MemoryDocument.Memory)));
        Bridge.On("memory.reveal", a =>
        {
            var memory = AgentMemory.Standard();
            Directory.CreateDirectory(memory.Folder);
            // The file being written, selected in Explorer (as the Mac's Finder), or its folder while there is none.
            var file = a.OptStr("document") is { } name ? memory.File(name == "rules" ? MemoryDocument.Rules : MemoryDocument.Memory) : null;
            if (file != null && File.Exists(file)) Shell.Reveal(file); else Shell.OpenPath(memory.Folder);
            return null;
        });
        Bridge.On("chat.revealSkill", a =>
        {
            // Only one of Folio's own skills.
            if (ChatSkillLibrary.List(SkillsFolder).FirstOrDefault(k => k.Id == a.Str("id")) is { } skill) Shell.Reveal(skill.Folder);
            return null;
        });
        Bridge.OnAsync("chat.chooseAgent", async a =>
        {
            // Another agent at any time (CHAT-16): it is told what was said before it joined; chosen while an answer is
            // being written, it takes over when that answer ends.
            if (!Enum.TryParse<LocalAgent>(a.Str("agent"), true, out var agent)) return;
            var name = ChatSession.AgentName(agent);
            M.Settings.SetRaw("chatAgent", JsonValue.Create(name));
            // The picker chooses the agent, its model and its level at once (agent ▸ model ▸ level).
            foreach (var (field, setting) in new[] { ("model", "chatModels"), ("effort", "chatEfforts") })
            {
                if (a.OptStr(field) is not { Length: > 0 } value) continue;
                var table = ChatTable(setting);
                table[name] = value;
                M.Settings.SetRaw(setting, JsonSerializer.SerializeToNode(table));
            }
            await Chat.SwitchAgent(agent, a.OptStr("model") ?? ChatTable("chatModels").GetValueOrDefault(name),
                a.OptStr("effort") ?? ChatTable("chatEfforts").GetValueOrDefault(name));
        });
        Bridge.On("chat.addContext", a =>
        {
            var items = a.Raw("items").EnumerateArray().Select(i => new ChatContextItem(i.GetProperty("kind").GetString()!, i.GetProperty("ref").GetString()!,
                i.GetProperty("label").GetString() ?? "")).ToList();
            Chat.AddContext(items);
            return null;
        });
        Bridge.On("chat.removeContext", a =>
        {
            var session = Chat;
            if (session.Context.FirstOrDefault(c => c.Id == a.Str("id")) is { } item) session.RemoveContext(item);
            return null;
        });
        Bridge.On("chat.terminal", a =>
        {
            var session = Chat;
            if (a.Str("action") == "continue")
            {
                if (session.TerminalCommand() is { } c) OpenTerminal(c.Command, c.Folder);
            }
            else if (ChatCatalog.Entry(session.Agent).LoginCommand is { } login && session.Agent.Locate() is { } executable)
                OpenTerminal([executable, .. login.Skip(1)], Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
            return null;
        });
        Bridge.On("chat.reveal", a =>
        {
            var folder = Chat.Workspace.Folder;
            if (Directory.Exists(folder)) Process.Start(new ProcessStartInfo("explorer.exe", $"\"{folder}\"") { UseShellExecute = true });
            return null;
        });
        Bridge.On("chat.insertNote", a =>
        {
            var item = a.Str("item");
            var note = M.Library.Note(item);
            var text = a.Str("text").Trim();
            // An answer already in the note (inserted before, maybe from another chat) is not added again.
            if (note.Contains(text, StringComparison.Ordinal)) return (object?)new { added = false };
            M.Perform(() => M.Library.SetNote(note.TrimEnd().Length == 0 ? text : note.TrimEnd() + "\n\n" + text, item));
            return new { added = true };
        });
        Bridge.OnAsync("chat.adapter", async a =>
        {
            switch (a.Str("action"))
            {
                case "install": await ChatAdapters.Install(LocalAgent.Amp, AdaptersFolder); break;
                case "remove": ChatAdapters.Remove(LocalAgent.Amp, AdaptersFolder); break;
            }
            var adapter = ChatAdapters.For(LocalAgent.Amp)!;
            return (object?)new { installed = ChatAdapters.Installed(LocalAgent.Amp, AdaptersFolder) != null, name = adapter.Name, version = adapter.Version,
                                  repository = adapter.Repository, license = adapter.License };
        });
    }

    /// <summary>Opens a command in Windows Terminal (else PowerShell) in a folder: sign in, or continue a session.</summary>
    static void OpenTerminal(IReadOnlyList<string> command, string folder)
    {
        static string Quote(string s) => "'" + s.Replace("'", "''") + "'";
        var line = $"Set-Location -LiteralPath {Quote(folder)}; & {string.Join(' ', command.Select(Quote))}";
        var encoded = Convert.ToBase64String(System.Text.Encoding.Unicode.GetBytes(line));
        var terminal = LocalProcess.FindOnPathPublic("wt");
        var info = terminal != null
            ? new ProcessStartInfo(terminal) { ArgumentList = { "-d", folder, "powershell.exe", "-NoExit", "-EncodedCommand", encoded }, UseShellExecute = false }
            : new ProcessStartInfo("powershell.exe") { ArgumentList = { "-NoExit", "-EncodedCommand", encoded }, UseShellExecute = true };
        try { Process.Start(info); } catch (Exception e) { Dialogs.Message(Loc.S("无法打开终端"), e.Message).Fire(); }
    }

    /// <summary>Folio is quitting: every chat's agent ends and the channel closes.</summary>
    public static void ShutDownChats()
    {
        _chat?.Close().Fire();
        foreach (var session in Finishing) session.Close().Fire();
        ChatProcess.TerminateAll();
        _channel?.Stop();
    }

    /// <summary>Windows that may show a reader, the one in use first: the page in each answers for its last used reader tab.</summary>
    internal static List<HostWindow> ReaderWindows() => [.. App.DocumentWindows.OrderByDescending(w => w.ContainsFocus || Form.ActiveForm == w)];
}

/// <summary>The reader channel (CHAT-12): HTTP on 127.0.0.1 at a port the system picks, with a token made at launch. The
/// page answers for its reader (state, showing a quote, a highlight) through the bridge.</summary>
public sealed class ReaderChannelServer
{
    TcpListener? _listener;
    readonly string _token = Guid.NewGuid().ToString("N") + Guid.NewGuid().ToString("N");
    public ReaderChannel.Endpoint? Endpoint { get; private set; }

    public void Start()
    {
        if (_listener != null) return;
        try
        {
            var listener = new TcpListener(IPAddress.Loopback, 0);
            listener.Start();
            _listener = listener;
            Endpoint = new ReaderChannel.Endpoint(((IPEndPoint)listener.LocalEndpoint).Port, _token);
            ReaderChannel.Publish(Endpoint);
            AcceptLoop(listener).Fire();
        }
        catch (SocketException) { _listener = null; }
    }

    public void Stop()
    {
        try { _listener?.Stop(); } catch { }
        _listener = null;
        Endpoint = null;
        ReaderChannel.Withdraw();
    }

    async Task AcceptLoop(TcpListener listener)
    {
        while (true)
        {
            TcpClient client;
            try { client = await listener.AcceptTcpClientAsync(); } catch { return; }
            Handle(client).Fire();
        }
    }

    async Task Handle(TcpClient client)
    {
        using var _ = client;
        var stream = client.GetStream();
        var buffer = new byte[64 * 1024];
        int length = 0;
        Request? request;
        while (true)
        {
            if (length == buffer.Length) Array.Resize(ref buffer, buffer.Length * 2);
            int read;
            try { read = await stream.ReadAsync(buffer.AsMemory(length, buffer.Length - length)); } catch { return; }
            if (read == 0) return;
            length += read;
            var (state, parsed, error) = Parse(buffer, length);
            if (state == ParseState.Incomplete) continue;
            if (state == ParseState.Invalid) { await Write(stream, Response.Error(error!, 400)); return; }
            request = parsed;
            break;
        }
        Response response;
        try { response = await Route(request!); }
        catch (Exception e) { response = Response.Error(e.Message, 422); }
        await Write(stream, response);
    }

    static async Task Write(NetworkStream stream, Response response)
    {
        try { await stream.WriteAsync(response.Serialized()); } catch { }
    }

    async Task<Response> Route(Request request)
    {
        // Only folio-cli knows the token; a web page cannot set the header without CORS, which is not offered.
        if (!IsLocalHost(request.HeaderValue("host")) || request.HeaderValue(ReaderChannel.TokenHeader) != _token || request.HeaderValue("origin") != null)
            return Response.Error("Forbidden", 403);
        var body = request.Json() as JsonObject ?? [];
        var op = request.Path switch { "/reader/state" => "state", "/reader/goto" => "goto", "/reader/highlight" => "highlight", _ => null };
        if (op == null || request.Method != "POST") return Response.Error("Not found", 404);
        var tcs = new TaskCompletionSource<Response>();
        App.Ui.TryEnqueue(async () =>
        {
            try
            {
                JsonNode? node = null;
                foreach (var window in Api.ReaderWindows())
                {
                    var answer = await window.Bridge.Request("reader.chat", new { reader = "", op, args = body });
                    node = JsonNode.Parse(answer.GetRawText());
                    if (node.At("none").Bool() != true) break;
                    node = null;
                }
                if (node == null) { tcs.SetResult(Response.Error("No paper is open in Folio's reader.", 404)); return; }
                tcs.SetResult(node.At("error").Str() is { } error ? Response.Error(error, 422) : Response.Json(node));
            }
            catch (Exception e) { tcs.TrySetResult(Response.Error(e.Message, 422)); }
        });
        return await tcs.Task;
    }
}
