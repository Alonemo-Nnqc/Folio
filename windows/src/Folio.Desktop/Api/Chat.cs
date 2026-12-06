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

/// <summary>The reader's 对话 tab (CHAT-01…15) on Windows: one ChatSession per panel, reached by the panel's key; changes go
/// back to the page as "chat.state" and "chat.message" events. The page renders them with the transcript shared with
/// macOS (shared/agent-chat).</summary>
public static partial class Api
{
    /// <summary>What probed agents offer, read once per run.</summary>
    static readonly System.Collections.Concurrent.ConcurrentDictionary<LocalAgent, IReadOnlyList<ConfigOption>> Probed = new();

    sealed class ChatPanel
    {
        public required ChatSession Session;
        public required HostWindow? Window;
        public required string ReaderSession;
        /// <summary>The reader's paper; null for the library window's chat, which belongs to no paper (CHAT-17).</summary>
        public required string? ItemId;
        /// <summary>What sends the chat's changes to this panel's page: removed when the panel leaves the chat.</summary>
        public Action<ChatSession, ChatMessage?>? Listener;
    }

    static readonly Dictionary<string, ChatPanel> ChatPanels = [];
    static List<LocalAgent>? _chatAgents;
    static Task? _searchingChatAgents;
    static ReaderChannelServer? _channel;

    static string ChatsFolder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Folio", "Chats");
    static JsonObject SkillsState() => new()
    {
        ["builtIn"] = new JsonArray([.. ReadingSkills.All.Select(k => (JsonNode)new JsonObject { ["id"] = k.Id, ["name"] = k.Action is { } action ? Loc.S(action) : k.Id })]),
        ["own"] = new JsonArray([.. ChatSkillLibrary.List(SkillsFolder).Select(k => (JsonNode)new JsonObject { ["id"] = k.Id, ["name"] = k.Name, ["description"] = k.Description })]),
    };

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

    static ChatPanel Panel(Args a) => ChatPanels.TryGetValue(a.Str("key"), out var p) ? p : throw new InvalidOperationException("Chat is gone");

    static ChatSession NewSession(string? itemId)
    {
        var agent = DefaultAgent() ?? LocalAgent.Claude;
        var name = ChatSession.AgentName(agent);
        var context = itemId != null && M.Settings.Raw("chatAttachPaper")?.GetValue<bool>() != false && M.Snapshot.Items.TryGetValue(itemId, out var item)
            ? new List<ChatContextItem> { new("item", itemId, item.Title) } : [];
        return new ChatSession(M.Library, ChatEnvironmentNow(), agent, ChatTable("chatModels").GetValueOrDefault(name), ChatTable("chatEfforts").GetValueOrDefault(name), context);
    }

    /// <summary>The chat already live in another panel: the library's and a reader's show the same chat as one (one
    /// agent, one transcript), and it ends when the last of them leaves it.</summary>
    static ChatSession? Live(string conversationId)
    {
        Finishing.RemoveAll(s => !s.IsRunning);
        return ChatPanels.Values.Select(p => p.Session).FirstOrDefault(s => s.Conversation.Id == conversationId)
            ?? Finishing.FirstOrDefault(s => s.Conversation.Id == conversationId);
    }

    /// <summary>Chats every panel left while they were answering: they finish (and are kept) before their agent ends.</summary>
    static readonly List<ChatSession> Finishing = [];

    /// <summary>The session from its record, or as it is live elsewhere.</summary>
    static ChatSession Session(ChatConversationRecord record) => Live(record.Id) ?? new ChatSession(M.Library, ChatEnvironmentNow(), record);

    /// <summary>The panel at <paramref name="key"/> leaves its chat; the last panel to leave ends its agent.</summary>
    static void Leave(string key)
    {
        if (!ChatPanels.Remove(key, out var panel)) return;
        if (panel.Listener != null) panel.Session.Changed -= panel.Listener;
        if (ChatPanels.Values.Any(p => ReferenceEquals(p.Session, panel.Session))) return;
        if (panel.Session.IsRunning && !Finishing.Contains(panel.Session)) Finishing.Add(panel.Session);
        panel.Session.Release().Fire();
    }

    /// <summary>Chats from the library to go on beside their paper (在阅读器中继续), by the paper.</summary>
    static readonly Dictionary<string, string> ContinueInReader = [];

    static void Attach(string key, ChatPanel panel)
    {
        panel.Session.Keep();
        Finishing.Remove(panel.Session);
        // The same chat again (its window, its paper may have changed): already listened to.
        if (ChatPanels.TryGetValue(key, out var old) && ReferenceEquals(old.Session, panel.Session))
        {
            panel.Listener = old.Listener;
            ChatPanels[key] = panel;
            return;
        }
        if (old != null) Leave(key);
        ChatPanels[key] = panel;
        // Streamed text arrives many times a second: the page gets each message at most every 50 ms.
        var pending = new HashSet<string>();
        bool scheduled = false;
        panel.Listener = (session, message) => App.Ui.TryEnqueue(() =>
        {
            // The panel now at this key (its window may have changed since).
            if (!ChatPanels.TryGetValue(key, out var current) || !ReferenceEquals(current.Session, session)) return;
            if (message == null) { current.Window?.Bridge.Emit("chat.state", new { key, state = ChatState(session, current.ItemId == null) }); return; }
            pending.Add(message.Id);
            if (scheduled) return;
            scheduled = true;
            Task.Delay(50).ContinueWith(_ => App.Ui.TryEnqueue(() =>
            {
                scheduled = false;
                foreach (var id in pending.ToList())
                    if (session.Messages.FirstOrDefault(m => m.Id == id) is { } m && ChatPanels.TryGetValue(key, out var shown))
                        shown.Window?.Bridge.Emit("chat.message", new { key, message = m.TranscriptJson(ErrorAction) });
                pending.Clear();
            }));
        });
        panel.Session.Changed += panel.Listener;
    }

    static string? ErrorAction(FailureKind kind) => kind switch
    {
        FailureKind.NeedsSetup => "login",
        FailureKind.NotInstalled => "settings",
        FailureKind.RateLimited or FailureKind.Crashed or FailureKind.Other => "retry",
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

    static JsonObject ChatState(ChatSession s, bool inLibrary = false) => new()
    {
        ["conversation"] = new JsonObject { ["id"] = s.Conversation.Id, ["title"] = s.Conversation.Title, ["agent"] = s.Conversation.Agent,
                                           ["model"] = s.Conversation.Model, ["effort"] = s.Conversation.Effort, ["sessionId"] = s.Conversation.SessionId },
        ["context"] = new JsonArray([.. s.Context.Select(c => (JsonNode)new JsonObject { ["id"] = c.Id, ["kind"] = c.Kind, ["ref"] = c.Ref, ["label"] = c.Label, ["page"] = c.Page })]),
        ["messages"] = new JsonArray([.. s.Messages.Select(m => (JsonNode)m.TranscriptJson(ErrorAction))]),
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
        ["actions"] = new JsonArray([.. ReadingSkills.Actions(PaperCount(s), inLibrary, DisabledSkills).Select(k => (JsonNode)new JsonObject { ["id"] = k.Id, ["name"] = Loc.S(k.Action!) })]),
    };

    static List<object> Summaries(IEnumerable<ChatConversationSummary> list) => list.Select(s => (object)new
    {
        id = s.Conversation.Id, title = s.Conversation.Title, agent = s.Conversation.Agent, model = s.Conversation.Model, modified = Ms(s.Conversation.DateModified),
        papers = s.Context.Where(c => c.Kind == "item").Select(c => c.Label).ToList(),
        agents = s.Agents,
        // Still writing an answer (left while it did, or open elsewhere).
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
        // The panel appeared, or the reader moved to another paper: the latest chat about it, else a new one.
        Bridge.OnAsync("chat.open", async a =>
        {
            if (_chatAgents == null) await SearchAgents();
            var key = a.Str("key");
            var itemId = a.OptStr("item");
            var library = itemId == null;
            // 在阅读器中继续 from the library: that chat, here.
            if (itemId != null && ContinueInReader.Remove(itemId, out var continued) && M.Library.ChatConversation(continued) is { } wanted)
            {
                var shared = Session(wanted);
                Attach(key, new ChatPanel { Session = shared, Window = a.Window, ReaderSession = a.OptStr("reader") ?? "", ItemId = itemId });
                return (object?)new { state = ChatState(shared), agents = Offered().Select(AgentInfo).ToList() };
            }
            if (ChatPanels.TryGetValue(key, out var existing) && existing.ItemId == itemId)
            {
                // The library's chat outlives its panel: shown again, it goes to the panel's window.
                existing.Window = a.Window;
                return (object?)new { state = ChatState(existing.Session, library), agents = Offered().Select(AgentInfo).ToList() };
            }
            if (itemId != null && ChatPanels.TryGetValue(key, out existing) && !existing.Session.IsStarted)
            {
                if (M.Snapshot.Items.TryGetValue(itemId, out var paper) && M.Settings.Raw("chatAttachPaper")?.GetValue<bool>() != false)
                    existing.Session.ReplaceDefaultPaper(new ChatContextItem("item", itemId, paper.Title));
                existing.ItemId = itemId;
                return new { state = ChatState(existing.Session), agents = Offered().Select(AgentInfo).ToList() };
            }
            // The library starts a new chat; the earlier ones are in 历史.
            var latest = itemId == null ? null : M.Library.ChatConversationsAbout(itemId).FirstOrDefault();
            var session = latest != null ? Session(latest.Conversation) : NewSession(itemId);
            Attach(key, new ChatPanel { Session = session, Window = a.Window, ReaderSession = a.OptStr("reader") ?? "", ItemId = itemId });
            return new { state = ChatState(session, library), agents = Offered().Select(AgentInfo).ToList() };
        });
        Bridge.On("chat.new", a =>
        {
            var key = a.Str("key");
            var itemId = a.OptStr("item");
            var session = NewSession(itemId);
            Attach(key, new ChatPanel { Session = session, Window = a.Window, ReaderSession = a.OptStr("reader") ?? "", ItemId = itemId });
            return ChatState(session, itemId == null);
        });
        Bridge.On("chat.load", a =>
        {
            var key = a.Str("key");
            var record = M.Library.ChatConversation(a.Str("id")) ?? throw new InvalidOperationException("Chat not found");
            var old = Panel(a);
            var session = Session(record);
            Attach(key, new ChatPanel { Session = session, Window = a.Window, ReaderSession = old.ReaderSession, ItemId = old.ItemId });
            return ChatState(session, old.ItemId == null);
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
            // Every panel showing it (here and in another window) goes on with a new chat; its agent ends.
            foreach (var (key, panel) in ChatPanels.Where(p => p.Value.Session.Conversation.Id == id).ToList())
            {
                var fresh = NewSession(panel.ItemId);
                Attach(key, new ChatPanel { Session = fresh, Window = panel.Window, ReaderSession = panel.ReaderSession, ItemId = panel.ItemId });
                panel.Window?.Bridge.Emit("chat.state", new { key, state = ChatState(fresh, panel.ItemId == null) });
            }
            M.Library.DeleteChatConversation(id);
            try { Directory.Delete(Path.Combine(ChatsFolder, id), true); } catch { }
            return null;
        });
        // Boxes the user adjusted on a figure tour's canvas, kept with the chat (a file in its working folder), by figure:
        // with `manual` they are saved, without it they are read.
        Bridge.On("chat.figureEdits", a =>
        {
            var file = Path.Combine(Panel(a).Session.Workspace.Folder, ".figure-boxes.json");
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
            if (ChatPanels.Values.FirstOrDefault(p => p.Session.Conversation.Id == a.Str("id")) is { } open) open.Session.Rename(a.Str("title"));
            else M.Library.RenameChatConversation(a.Str("id"), a.Str("title"));
            return null;
        });
        Bridge.On("chat.send", a =>
        {
            var quotes = a.Raw("quotes").ValueKind == JsonValueKind.Array
                ? a.Raw("quotes").EnumerateArray().Select(q => new ChatContextItem("selection", q.GetProperty("text").GetString()!, q.TryGetProperty("label", out var l) ? l.GetString() ?? "" : "",
                    q.TryGetProperty("page", out var p) && p.ValueKind == JsonValueKind.Number ? p.GetInt32() : null, Panel(a).ItemId)).ToList()
                : [];
            Panel(a).Session.Send(a.Str("text"), quotes).Fire();
            return null;
        });
        Bridge.On("chat.run", a =>
        {
            if (ReadingSkills.All.FirstOrDefault(s => s.Id == a.Str("skill")) is { } skill) Panel(a).Session.Run(skill).Fire();
            return null;
        });
        Bridge.OnAsync("chat.cancel", a => Panel(a).Session.Cancel());
        // The 对话 tab is showing: the agent starts ahead of the first message, so the pickers list its own models.
        Bridge.On("chat.connect", a =>
        {
            if (ChatPanels.TryGetValue(a.Str("key"), out var panel)) _ = panel.Session.Connect();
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
        Bridge.OnAsync("chat.answer", a => Panel(a).Session.Answer(a.Str("id"), a.Str("answer") switch
        {
            "allow_once" => PermissionAnswer.AllowOnce, "allow_for_chat" => PermissionAnswer.AllowForChat, _ => PermissionAnswer.Reject,
        }));
        Bridge.OnAsync("chat.choose", async a =>
        {
            var panel = Panel(a);
            var category = a.Str("category") == "model" ? OptionCategory.Model : OptionCategory.Effort;
            var setting = category == OptionCategory.Model ? "chatModels" : "chatEfforts";
            var table = ChatTable(setting);
            table[panel.Session.Conversation.Agent] = a.Str("value");
            M.Settings.SetRaw(setting, JsonSerializer.SerializeToNode(table));
            await panel.Session.Choose(category, a.Str("value"));
        });
        // 设置 ▸ AI ▸ 阅读对话 ▸ 技能 (CHAT-19): Folio's skills and the user's own, which are on, import and removal.
        Bridge.On("chat.skills", _ => SkillsState());
        Bridge.On("chat.importSkills", a =>
        {
            try { ChatSkillLibrary.Import(a.Str("path"), SkillsFolder); }
            catch (ChatSkillLibrary.NoSkillException) { return new JsonObject { ["error"] = Loc.S("这里没有技能：技能是一个含有 SKILL.md 的文件夹"), ["state"] = SkillsState() }; }
            return new JsonObject { ["state"] = SkillsState() };
        });
        Bridge.On("chat.removeSkill", a =>
        {
            if (ChatSkillLibrary.List(SkillsFolder).FirstOrDefault(k => k.Id == a.Str("id")) is { } skill) ChatSkillLibrary.Remove(skill);
            return SkillsState();
        });
        Bridge.On("chat.revealSkills", _ => { Directory.CreateDirectory(SkillsFolder); Shell.OpenPath(SkillsFolder); return null; });
        Bridge.OnAsync("chat.chooseAgent", async a =>
        {
            var panel = Panel(a);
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
            await panel.Session.SwitchAgent(agent, a.OptStr("model") ?? ChatTable("chatModels").GetValueOrDefault(name),
                a.OptStr("effort") ?? ChatTable("chatEfforts").GetValueOrDefault(name));
        });
        Bridge.On("chat.addContext", a =>
        {
            var items = a.Raw("items").EnumerateArray().Select(i => new ChatContextItem(i.GetProperty("kind").GetString()!, i.GetProperty("ref").GetString()!,
                i.GetProperty("label").GetString() ?? "")).ToList();
            Panel(a).Session.AddContext(items);
            return null;
        });
        Bridge.On("chat.removeContext", a =>
        {
            var session = Panel(a).Session;
            if (session.Context.FirstOrDefault(c => c.Id == a.Str("id")) is { } item) session.RemoveContext(item);
            return null;
        });
        Bridge.On("chat.terminal", a =>
        {
            var session = Panel(a).Session;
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
            var folder = Panel(a).Session.Workspace.Folder;
            if (Directory.Exists(folder)) Process.Start(new ProcessStartInfo("explorer.exe", $"\"{folder}\"") { UseShellExecute = true });
            return null;
        });
        Bridge.On("chat.insertNote", a =>
        {
            // The reader's paper, or the one the library's chat named (CHAT-17).
            var item = a.OptStr("item") ?? Panel(a).ItemId;
            if (item == null) return (object?)new { added = false };
            var note = M.Library.Note(item);
            var text = a.Str("text").Trim();
            // An answer already in the note (inserted before, maybe from another chat) is not added again.
            if (note.Contains(text, StringComparison.Ordinal)) return (object?)new { added = false };
            M.Perform(() => M.Library.SetNote(note.TrimEnd().Length == 0 ? text : note.TrimEnd() + "\n\n" + text, item));
            return new { added = true };
        });
        Bridge.On("chat.close", a =>
        {
            Leave(a.Str("key"));
            return null;
        });
        // 在阅读器中继续: the library's chat beside one of its papers, the same chat there. A reader already open on the
        // paper takes it now; one about to open takes it when its panel asks for its chat.
        Bridge.On("chat.continueInReader", a =>
        {
            var session = Panel(a).Session;
            var itemId = a.Str("item");
            foreach (var (key, panel) in ChatPanels.Where(p => p.Value.ItemId == itemId).ToList())
            {
                Attach(key, new ChatPanel { Session = session, Window = panel.Window, ReaderSession = panel.ReaderSession, ItemId = itemId });
                panel.Window?.Bridge.Emit("chat.state", new { key, state = ChatState(session) });
                return null;
            }
            ContinueInReader[itemId] = session.Conversation.Id;
            return null;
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
        foreach (var panel in ChatPanels.Values) panel.Session.Close().Fire();
        ChatProcess.TerminateAll();
        _channel?.Stop();
    }

    /// <summary>The reader a tool call is for: the one next to its chat, else the frontmost reader tab's.</summary>
    internal static (HostWindow Window, string Reader)? ReaderFor(string? chat)
    {
        var panel = chat != null ? ChatPanels.Values.FirstOrDefault(p => p.Session.Conversation.Id == chat) : null;
        panel ??= ChatPanels.Values.LastOrDefault(p => p.Window == App.ActiveTabWindow) ?? ChatPanels.Values.LastOrDefault();
        if (panel?.Window is { } window) return (window, panel.ReaderSession);
        return App.ActiveTabWindow is { } active ? (active, "") : null;
    }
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
                if (Api.ReaderFor(body["chat"].Str()) is not { } target) { tcs.SetResult(Response.Error("No paper is open in Folio's reader.", 404)); return; }
                var answer = await target.Window.Bridge.Request("reader.chat", new { reader = target.Reader, op, args = body });
                var node = JsonNode.Parse(answer.GetRawText());
                tcs.SetResult(node.At("error").Str() is { } error ? Response.Error(error, 422) : Response.Json(node ?? new JsonObject()));
            }
            catch (Exception e) { tcs.TrySetResult(Response.Error(e.Message, 422)); }
        });
        return await tcs.Task;
    }
}
