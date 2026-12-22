using System.Text.Json.Nodes;
using Folio.Core.Agent;
using Folio.Core.Translate.Services;

namespace Folio.Core.Chat;

// Port of macos/.../FolioChat/ChatSession.swift. The Windows app shows it through the bridge (Api/Chat.cs): every change
// raises Changed, and the page asks for the state it needs.

/// <summary>What the app provides to every chat.</summary>
public sealed record ChatEnvironment(string ChatsFolder)
{
    public string? FolioCli { get; init; }
    public IReadOnlyDictionary<string, string> ToolEnvironment { get; init; } = new Dictionary<string, string>();
    public ChatAccess Access { get; init; } = ChatAccess.ReadOnly;
    public string Language { get; init; } = "";
    /// <summary>The user's own skills that are on: folders with a SKILL.md (设置 ▸ AI ▸ 阅读对话 ▸ 技能).</summary>
    public IReadOnlyList<string> CustomSkills { get; init; } = [];
    /// <summary>Folio's skills that are turned off, by id.</summary>
    public IReadOnlySet<string> DisabledSkills { get; init; } = new HashSet<string>();
    public IReadOnlyDictionary<LocalAgent, string> CustomPaths { get; init; } = new Dictionary<LocalAgent, string>();
    public string? AdaptersFolder { get; init; }
    /// <summary>The rules and the memory all agents share, and whether they may change them (设置 ▸ 智能体 ▸ 记忆与规则).</summary>
    public AgentMemory? Memory { get; init; }
    public bool MemoryUpdates { get; init; } = true;
}

public static class ChatDrivers
{
    public static async Task<IChatDriver> Make(ChatSetup setup)
    {
        if (setup.ViaAdapter) return AcpDriver.Create(setup);
        return ChatCatalog.Entry(setup.Agent).Driver switch
        {
            DriverKind.Acp => AcpDriver.Create(setup),
            DriverKind.Codex => CodexDriver.Create(setup),
            DriverKind.Claude => ClaudeStreamDriver.Create(setup),
            DriverKind.Pi => PiRpcDriver.Create(setup),
            // One process for every chat and translation; a version without `agy acp` gets one of its own, as before.
            DriverKind.Agy => await AgyServer.IsSupported(setup.Executable)
                ? new AcpDriver(setup, new AgyTransport(AgyServer.Shared(setup.Executable))) : new AgyStreamDriver(setup),
            _ => new OneShotDriver(setup),
        };
    }
}

/// <summary>One reading chat (CHAT-01…CHAT-07): its messages, the agent's options, and the agent process behind it,
/// started on the first message and resumed after a restart.</summary>
public sealed class ChatSession
{
    readonly Library _library;
    /// <summary>Where the chat is written: nowhere once it was deleted (Discard).</summary>
    Library? Store => _discarded ? null : _library;
    volatile bool _discarded;
    DateTime _lastSaved = DateTime.UtcNow;
    readonly ChatEnvironment _environment;
    readonly object _lock = new();
    readonly SemaphoreSlim _turn = new(1, 1);
    IChatDriver? _driver;
    ChatReducer _reducer = new();
    List<ChatPaper> _papers = [];
    bool _contextPending = true, _restartAfterTurn;
    List<ChatContextItem> _added = [];
    CancellationTokenSource? _idle;
    /// The agent being started, which a message sent meanwhile waits for instead of starting another.
    Task<IChatDriver>? _starting;
    /// Counts agents stopped: one that finishes starting after it was stopped is closed again.
    int _generation;
    /// The context the running agent's working folder was prepared with.
    List<ChatContextItem> _preparedContext = [];
    /// The shared rules and memory as the running agent knows them (ChatWorkspace.MemoryNow).
    string _toldMemory = "";
    /// Each agent that took part (CHAT-16): its own session and how many messages it has seen.
    readonly Dictionary<string, ChatAgentSessionRecord> _agentSessions = [];

    public ChatConversationRecord Conversation { get; private set; }
    public List<ChatContextItem> Context { get; private set; }
    public List<ChatMessage> Messages { get; } = [];
    public IReadOnlyList<ConfigOption> Options { get; private set; } = [];
    public IReadOnlyList<ChatCommand> Commands { get; private set; } = [];
    public bool IsRunning { get; private set; }
    public bool IsConnecting { get; private set; }
    public string Status { get; private set; } = "";
    public IReadOnlyList<ChatPaper> Papers => _papers;
    public LocalAgent Agent => Enum.TryParse<LocalAgent>(Conversation.Agent, true, out var a) ? a : LocalAgent.Claude;
    public bool IsStarted => Messages.Count > 0;
    /// <summary>The agents that answered, in the order they joined.</summary>
    public List<string> Agents => Messages.Select(m => m.Author?.Agent).OfType<string>().Distinct().ToList();
    /// <summary>Messages the current agent has not seen (other agents answered them): told to it with the next message.
    /// One-shot agents get the whole conversation with every message anyway.</summary>
    int? UnseenStart
    {
        get
        {
            if (!IsStarted || UsesHistory) return null;
            var seen = _agentSessions.GetValueOrDefault(Conversation.Agent)?.SeenPosition ?? 0;
            return seen < Messages.Count ? seen : null;
        }
    }
    bool UsesHistory => ChatCatalog.Entry(Agent).Driver == DriverKind.OneShot
        && !(_environment.AdaptersFolder is { } folder && ChatAdapters.Installed(Agent, folder) != null);
    public ChatWorkspace Workspace => new(Path.Combine(_environment.ChatsFolder, Conversation.Id), _environment.Language,
        ReadingSkills.All.Where(k => !_environment.DisabledSkills.Contains(k.Id)).ToList(), _environment.CustomSkills, _environment.Memory, _environment.MemoryUpdates);

    /// <summary>Something changed: the message with this id, or (null) the session itself.</summary>
    public event Action<ChatSession, ChatMessage?>? Changed;

    public static readonly TimeSpan IdleTimeout = TimeSpan.FromMinutes(10);

    public ChatSession(Library library, ChatEnvironment environment, LocalAgent agent, string? model, string? effort, List<ChatContextItem> context)
    {
        _library = library;
        _environment = environment;
        Conversation = ChatConversationRecord.New(AgentName(agent), model, effort);
        Context = context;
    }

    public ChatSession(Library library, ChatEnvironment environment, ChatConversationRecord conversation)
    {
        _library = library;
        _environment = environment;
        Conversation = conversation;
        Context = library.ChatContext(conversation.Id).Select(ChatContextItem.FromRecord).ToList();
        foreach (var m in library.ChatMessages(conversation.Id))
        {
            var message = ChatMessage.FromStored(m.Id, m.Role, m.Content, m.DateCreated);
            if (m.Agent is { } agent) message.Author = new ChatAuthor(agent, m.Model, m.Effort);
            Messages.Add(message);
        }
        foreach (var record in library.ChatAgentSessions(conversation.Id)) _agentSessions[record.Agent] = record;
    }

    /// <summary>The name the database keeps (the Mac app's LocalAgent raw value).</summary>
    public static string AgentName(LocalAgent agent) => agent.ToString().ToLowerInvariant();

    void Raise(ChatMessage? message = null) => Changed?.Invoke(this, message);

    /// <summary>The messages as the transcript takes them. Read under the lock: the agent's own thread adds to the one being
    /// written, and reading it meanwhile throws.</summary>
    public List<JsonObject> TranscriptJson(Func<FailureKind, string?> errorAction)
    {
        lock (_lock) return Messages.ConvertAll(m => m.TranscriptJson(errorAction));
    }

    public JsonObject? TranscriptJson(string messageId, Func<FailureKind, string?> errorAction)
    {
        lock (_lock) return Messages.Find(m => m.Id == messageId)?.TranscriptJson(errorAction);
    }

    // Context

    public void RemoveContext(ChatContextItem item)
    {
        if (IsStarted) return;
        Context.RemoveAll(c => c.Id == item.Id);
        ContextChangedBeforeStart();
        Raise();
    }

    public void AddContext(IEnumerable<ChatContextItem> items)
    {
        var fresh = items.Where(i => Context.All(c => c.Id != i.Id)).ToList();
        if (fresh.Count == 0) return;
        Context.AddRange(fresh);
        if (IsStarted)
        {
            _added.AddRange(fresh);
            _contextPending = true;
            SaveContext();
        }
        else ContextChangedBeforeStart();
        Raise();
    }

    /// An agent started ahead of the first message read another context: it starts again with this one.
    void ContextChangedBeforeStart()
    {
        if (_driver == null && _starting == null) return;
        _ = Task.Run(async () =>
        {
            await StopAgent();
            await Connect();
        });
    }

    void SaveContext() => Store?.SetChatContext(Context.Select(c => (c.Kind, c.StoredRef, c.Label)).ToList(), Conversation.Id);

    // Agent and options

    /// <summary>An agent chosen while another was answering: it takes over when that answer ends.</summary>
    public sealed record PendingSwitch(LocalAgent Agent, string? Model, string? Effort);
    public PendingSwitch? Pending { get; private set; }

    /// <summary>Choose another agent (CHAT-16). Mid-chat, the agent it moves to continues its own session if it took part
    /// before, and is told with the next message what was said since (ChatHandoff). While an answer is being written the
    /// choice waits for its end; choosing the agent that is answering takes the waiting choice back.</summary>
    public async Task SwitchAgent(LocalAgent agent, string? model, string? effort)
    {
        if (IsRunning)
        {
            Pending = agent == Agent ? null : new PendingSwitch(agent, model, effort);
            Raise();
            return;
        }
        Pending = null;
        await PerformSwitch(agent, model, effort);
    }

    async Task PerformSwitch(LocalAgent agent, string? model, string? effort)
    {
        await StopAgent();
        if (IsStarted) RememberSession();
        var name = AgentName(agent);
        Conversation = Conversation with
        {
            Agent = name, Model = model, Effort = effort,
            SessionId = IsStarted ? _agentSessions.GetValueOrDefault(name)?.SessionId : null,
        };
        Options = [];
        Commands = [];
        _restartAfterTurn = false;
        if (IsStarted) Store?.SaveChatConversation(Conversation);
        Raise();
    }

    /// The current agent has seen every message so far, in its session.
    void RememberSession()
    {
        int count;
        lock (_lock) count = Messages.Count;
        var record = new ChatAgentSessionRecord(Conversation.Id, Conversation.Agent, Conversation.SessionId, count);
        _agentSessions[Conversation.Agent] = record;
        Store?.SaveChatAgentSession(record);
    }

    public async Task Choose(OptionCategory category, string value)
    {
        Conversation = category switch
        {
            OptionCategory.Model => Conversation with { Model = value },
            OptionCategory.Effort => Conversation with { Effort = value },
            _ => Conversation,
        };
        if (IsStarted) Store?.SaveChatConversation(Conversation);
        Options = Options.Select(o => o.Category == category ? o with { Current = value } : o).ToList();
        Raise();
        var driver = _driver;
        if (driver == null) return;
        var id = Options.FirstOrDefault(o => o.Category == category)?.Id ?? (category == OptionCategory.Model ? ChatDriverBase.LegacyModelId : ChatDriverBase.LegacyEffortId);
        if (await driver.SetOption(id, value)) return;
        // Only when it starts: the next message resumes the session with the new choice.
        if (!IsRunning) await StopAgent(); else _restartAfterTurn = true;
    }

    ChatSetup Setup()
    {
        var agent = Agent;
        var executable = agent.Locate(_environment.CustomPaths.GetValueOrDefault(agent))
            ?? throw new ChatFailure(FailureKind.NotInstalled, Loc.S("找不到 %@ 命令", agent.Command()), new FailureAction("settings"));
        var servers = new List<McpServerSpec>();
        if (_environment.FolioCli is { } cli)
        {
            var env = new Dictionary<string, string>(_environment.ToolEnvironment) { ["FOLIO_CHAT_SESSION"] = Conversation.Id };
            if (_environment.Memory is { } memory) env[AgentMemory.FolderVariable] = memory.Folder;
            servers.Add(new McpServerSpec("folio", cli, ["mcp"], env));
        }
        var history = new List<HistoryTurn>();
        for (int i = 0; i + 1 < Messages.Count; i++)
            if (Messages[i].Role == "user" && Messages[i + 1].Role == "assistant") history.Add(new HistoryTurn(Messages[i].PlainText, Messages[i + 1].PlainText));
        var setup = new ChatSetup(agent, executable, Workspace.Folder)
        {
            Model = Conversation.Model, Effort = Conversation.Effort, Access = _environment.Access, ResumeId = Conversation.SessionId,
            Instructions = ChatWorkspace.Instructions(_papers, [], _environment.Language, Workspace.Skills), McpServers = servers, History = history,
        };
        if (_environment.AdaptersFolder is { } folder && ChatAdapters.Installed(agent, folder) is { } adapter)
            setup = setup with { Executable = adapter, ViaAdapter = true };
        return setup;
    }

    /// Starts the agent before the first message (CHAT-03), so the pickers show the models, levels and commands it
    /// reports at once. A failure waits for the first message, which shows it.
    public async Task Connect()
    {
        if (_driver != null || IsRunning) return;
        try { await EnsureAgent(); } catch { return; }
        if (_driver != null && !IsRunning) ScheduleIdleStop();
    }

    /// <summary>The driver the chat listens to, started if need be. Another start may take over meanwhile (another agent,
    /// other papers): then the message goes to that one, and the driver nobody listens to ends (as on macOS).</summary>
    async Task<IChatDriver> EnsureAgent()
    {
        var result = await EnsureAgentOnce();
        IChatDriver? current;
        lock (_lock) current = _driver;
        if (current != null && !ReferenceEquals(current, result))
        {
            await result.Close();
            return await EnsureAgent();
        }
        return result;
    }

    Task<IChatDriver> EnsureAgentOnce()
    {
        lock (_lock)
        {
            // A driver still starting is already set: wait for its start, or the message would reach it before its session.
            if (_starting is { } starting) return starting;
            if (_driver is { } running) return Task.FromResult(running);
            var task = StartAgent();
            _starting = task;
            _ = task.ContinueWith(_ => { lock (_lock) { if (_starting == task) _starting = null; } }, TaskScheduler.Default);
            return task;
        }
    }

    async Task<IChatDriver> StartAgent()
    {
        await Task.Yield();
        var generation = _generation;
        IsConnecting = true;
        Raise();
        try
        {
            var workspace = Workspace;
            var context = Context.ToList();
            var claude = Agent == LocalAgent.Claude;
            var (prepared, shared) = await Task.Run(() =>
            {
                if (claude) ClaudeMemory.Prepare(_environment.ChatsFolder, _environment.Memory);
                var now = workspace.MemoryNow();
                return (workspace.Prepare(context, _library), now);
            });
            // Stopped meanwhile (another agent, other papers): a newer start owns the session now.
            if (generation != _generation) throw new OperationCanceledException();
            _papers = prepared;
            _preparedContext = context;
            // A new session reads them with its instructions; one that goes on may know them as they were.
            _toldMemory = Conversation.SessionId is { } known ? workspace.MemoryOf(known) : shared;
            var driver = await ChatDrivers.Make(Setup());
            if (generation != _generation)
            {
                await driver.Close();
                throw new OperationCanceledException();
            }
            driver.Events += e => Handle(e, driver);
            _driver = driver;
            try { await driver.Start(); }
            catch
            {
                if (ReferenceEquals(_driver, driver)) _driver = null;
                await driver.Close();
                throw;
            }
            if (generation != _generation)
            {
                if (ReferenceEquals(_driver, driver)) _driver = null;
                await driver.Close();
                throw new OperationCanceledException();
            }
            _contextPending = true;
            NameSession();
            return driver;
        }
        finally
        {
            if (generation == _generation) IsConnecting = false;
            Raise();
        }
    }

    /// The agent's own history lists the session under the chat's title (issue 41): told when the chat gets its title, when
    /// it is renamed, and, for one renamed while its agent was not running, when the agent is next started.
    void NameSession()
    {
        var title = Conversation.Title;
        if (!IsStarted || title.Length == 0 || _driver is not { } driver || (Conversation.SessionId is { } id && Workspace.TitleOf(id) == title)) return;
        _ = Task.Run(async () =>
        {
            if (!await driver.SetTitle(title) || !ReferenceEquals(_driver, driver)) return;
            _sessionTitle = title;
            KeepSessionTitle();
        });
    }

    /// The title the running agent took. (A new session's id may come only after it.)
    volatile string? _sessionTitle;

    void KeepSessionTitle()
    {
        if (!_discarded && _sessionTitle is { } title && Conversation.SessionId is { } id) lock (_titles) Workspace.RememberTitle(title, id);
    }
    readonly object _titles = new();

    void Handle(ChatEvent e, IChatDriver source)
    {
        if (!ReferenceEquals(source, _driver)) return;
        switch (e)
        {
            case ChatEvent.SessionStarted started:
                if (Conversation.SessionId != started.Id)
                {
                    Conversation = Conversation with { SessionId = started.Id };
                    if (IsStarted)
                    {
                        Store?.SaveChatConversation(Conversation);
                        if (_agentSessions.GetValueOrDefault(Conversation.Agent) is { } record)
                        {
                            _agentSessions[Conversation.Agent] = record with { SessionId = started.Id };
                            Store?.SaveChatAgentSession(_agentSessions[Conversation.Agent]);
                        }
                    }
                }
                KeepSessionTitle();
                break;
            case ChatEvent.Options options:
                Options = options.List;
                if (Conversation.Model == null && options.List.FirstOrDefault(o => o.Category == OptionCategory.Model)?.Current is { } model) Conversation = Conversation with { Model = model };
                if (Conversation.Effort == null && options.List.FirstOrDefault(o => o.Category == OptionCategory.Effort)?.Current is { } effort) Conversation = Conversation with { Effort = effort };
                Raise();
                break;
            case ChatEvent.Commands commands:
                Commands = commands.List;
                Raise();
                break;
            case ChatEvent.Status status:
                // Progress while an answer is written; what an agent says between turns (start-up notes) is not shown.
                if (!IsRunning) break;
                Status = status.Text;
                Raise();
                break;
            case ChatEvent.Failed failed when !IsRunning:
                // Between turns: the process is gone; the next message starts it again and resumes.
                _driver = null;
                Status = failed.Failure.Kind == FailureKind.Crashed ? "" : failed.Failure.Message;
                Raise();
                break;
            default:
            {
                if (!IsRunning || e is ChatEvent.Failed) return;
                ChatMessage? last;
                lock (_lock)
                {
                    last = Messages.Count > 0 && Messages[^1].Role == "assistant" ? Messages[^1] : null;
                    if (last != null) _reducer.Apply(e, last);
                }
                if (last == null) return;
                // Kept as it is written (every few seconds and at each permission card): a long answer is not lost if
                // Folio quits or stops before its end.
                if (e is ChatEvent.Permission || DateTime.UtcNow - _lastSaved > TimeSpan.FromSeconds(4)) { Save(last); _lastSaved = DateTime.UtcNow; }
                Raise(last);
                break;
            }
        }
    }

    async Task StopAgent()
    {
        Interlocked.Increment(ref _generation);
        lock (_lock) _starting = null;
        var driver = _driver;
        _driver = null;
        _sessionTitle = null;
        IsConnecting = false;
        if (driver != null) await driver.Close();
    }

    // Sending

    /// <summary>Among what a session has been given: the instructions, for agents that may not read them in their folder.</summary>
    const string InstructionsMark = "AGENTS.md";

    /// <summary>What the user asks: `Text` as typed, `Quotes` the reader's selections that go with it, `Display` what the chat
    /// shows of it when it says more than that (a quick action's instruction).</summary>
    public sealed record Request(string Text, IReadOnlyList<ChatContextItem> Quotes, string? Display = null)
    {
        public string Id { get; } = Guid.NewGuid().ToString();

        /// <summary>As a stored message has it: a quick action by its name, for its instruction is not in the message.</summary>
        internal static Request From(ChatMessage message)
        {
            var shown = string.Join("\n", message.Blocks.OfType<ChatBlock.Text>().Select(t => t.Value));
            var action = ReadingSkills.All.FirstOrDefault(k => k.Action is { } name && (name == shown || Loc.S(name) == shown));
            return new Request(action == null ? shown : For(action, shown),
                message.Blocks.OfType<ChatBlock.Quote>().Select(q => new ChatContextItem("selection", q.Value, q.Label ?? "", q.Page)).ToList(), action == null ? null : shown);
        }

        internal static string For(ReadingSkills.Skill skill, string name) => name + "\n\n" + ReadingSkills.Prompt(skill);
    }

    /// <summary>Asked while an answer was being written: each is sent when the one before it has been answered. After an
    /// answer that was stopped or failed they wait for the user.</summary>
    public List<Request> Queue { get { lock (_lock) return [.. _queue]; } }
    readonly List<Request> _queue = [];

    /// <summary>Sends a message (CHAT-04), or lets it wait for the answer being written.</summary>
    public Task Send(string text, IReadOnlyList<ChatContextItem>? quotes = null, string? display = null) => Send(new Request(text.Trim(), quotes ?? [], display));

    async Task Send(Request request)
    {
        if (request.Text.Length == 0 && request.Quotes.Count == 0) return;
        bool waits;
        lock (_lock)
        {
            waits = IsRunning;
            if (waits) _queue.Add(request); else Begin();
        }
        if (waits) Raise(); else await Turns(request);
    }

    /// Under the lock: the session is taken for a turn.
    void Begin()
    {
        IsRunning = true;
        _stopping = _interrupted = false;
    }

    /// A turn, then those that waited for it.
    async Task Turns(Request request, int? again = null)
    {
        var goesOn = await Turn(request, again);
        while (goesOn)
        {
            lock (_lock)
            {
                // (Another message may have been sent just after the turn: it looks after the rest.)
                if (IsRunning || _queue.Count == 0) break;
                request = _queue[0];
                _queue.RemoveAt(0);
                Begin();
            }
            goesOn = await Turn(request, null);
        }
        if (CloseWhenDone && !IsRunning) await Close();
    }

    /// <summary>One that waits goes now: the answer being written is stopped for it.</summary>
    public async Task SendNow(string id)
    {
        Request? request;
        bool running;
        lock (_lock)
        {
            request = Take(id);
            if (request == null) return;
            running = IsRunning;
            if (running) { _queue.Insert(0, request); _interrupted = true; }
        }
        if (running) await Cancel(); else await Send(request);
    }

    /// <summary>Takes one that waits back.</summary>
    public Request? Unqueue(string id)
    {
        Request? request;
        lock (_lock) request = Take(id);
        if (request != null) Raise();
        return request;
    }

    Request? Take(string id)
    {
        var request = _queue.Find(r => r.Id == id);
        if (request != null) _queue.Remove(request);
        return request;
    }

    /// <summary>Asks the last question again, after an answer that failed, was stopped or never came. The question is not
    /// repeated: the new answer takes the place of one without words, and follows one that has some.</summary>
    public Task Retry()
    {
        Request request;
        int index;
        lock (_lock)
        {
            index = Messages.FindLastIndex(m => m.Role == "user");
            if (IsRunning || index < 0) return Task.CompletedTask;
            request = _lastRequest is { } last && last.Message == Messages[index].Id ? last.Request : Request.From(Messages[index]);
            Begin();
        }
        return Turns(request, index);
    }

    /// The last question as it was asked, by its message.
    (string Message, Request Request)? _lastRequest;
    /// The answer was stopped for the next message, not to end there.
    bool _interrupted;

    /// Asks the agent and writes down its answer; `again`: a question already in the chat, at this place. True when the
    /// messages that wait may follow.
    async Task<bool> Turn(Request request, int? again)
    {
        var (trimmed, quotes, display) = request;
        await _turn.WaitAsync();
        try
        {
            _idle?.Cancel();
            Status = "";
            // Turns other agents answered, which this one is told about first (CHAT-16).
            List<ChatMessage> unseen;
            lock (_lock) unseen = UnseenStart is { } from ? Messages.Take(again ?? Messages.Count).Skip(from).ToList() : [];
            var isFirst = !IsStarted;
            if (isFirst)
            {
                Conversation = Conversation with { Title = Title(display ?? trimmed, quotes), DateCreated = DateTime.UtcNow };
                Store?.SaveChatConversation(Conversation);
                SaveContext();
            }
            var added = _added.Count > 0 ? new ChatBlock.Context(_added.Select(a => a.Label).ToList()) : null;
            ChatMessage user;
            var answer = ChatMessage.New("assistant");
            if (again is { } place)
            {
                lock (_lock)
                {
                    user = Messages[place];
                    // What was added to the chat since goes with it.
                    if (added != null && !user.Blocks.OfType<ChatBlock.Context>().Any(c => c.Labels.SequenceEqual(added.Labels))) user.Blocks.Insert(Math.Max(user.Blocks.Count - 1, 0), added);
                    if (Messages[^1] is { Role: "assistant", HasWords: false } last)
                    {
                        answer = new ChatMessage(last.Id, "assistant");
                        Messages.Remove(last);
                    }
                }
            }
            else
            {
                user = ChatMessage.New("user");
                user.Blocks.AddRange(quotes.Select(q => (ChatBlock)new ChatBlock.Quote(q.Ref, q.Page, q.Label)));
                if (added != null) user.Blocks.Add(added);
                user.Blocks.Add(new ChatBlock.Text(display ?? trimmed));
            }
            _lastRequest = (user.Id, request);
            answer.IsStreaming = true;
            answer.Author = new ChatAuthor(Conversation.Agent, Conversation.Model, Conversation.Effort);
            // The agent got the message (and the turns it had not seen), whatever came of it.
            var reached = false;
            // Documents that went with it, and whether the turn came to its end.
            List<string> given = [];
            var arrived = false;
            lock (_lock)
            {
                if (again == null) Messages.Add(user);
                Messages.Add(answer);
                _lastSaved = DateTime.UtcNow;
                _reducer = new ChatReducer();
            }
            Save(user);
            Raise(user);
            Raise(answer);
            // Running from here, also while the agent starts: the panels offer to stop it.
            Raise();
            try
            {
                bool stale;
                lock (_lock) stale = isFirst && !_preparedContext.SequenceEqual(Context) && (_driver != null || _starting != null);
                if (stale) await StopAgent();
                bool ahead;
                lock (_lock) ahead = _driver != null && isFirst;
                var driver = await EnsureAgent();
                // Started ahead of the first message, before the chat had a title.
                if (ahead) NameSession();
                var prompt = new System.Text.StringBuilder();
                var files = new List<PromptBlock>();
                if (_contextPending)
                {
                    // Added while the agent runs: into its folder before it is told.
                    var context = Context.ToList();
                    if (!_preparedContext.SequenceEqual(context))
                    {
                        _papers = await Task.Run(() => Workspace.Prepare(context, _library));
                        _preparedContext = context;
                    }
                    var extras = (_added.Count == 0 ? Context : _added).Where(c => c.Kind is "selection" or "file" or "url").ToList();
                    var manifest = ChatWorkspace.Manifest(_papers, extras);
                    if (manifest.Length > 0) prompt.Append(manifest).Append('\n');
                    // The documents this agent's session does not have yet.
                    var has = Workspace.Given(Conversation.SessionId);
                    var attached = ChatAttachment.Fitting(Workspace.Attachments(_papers, context).Where(f => !has.Contains(f.Id)));
                    given = attached.Select(f => f.Id).ToList();
                    files.AddRange(attached.Select(f => new PromptBlock.File(f.Path, Path.GetFileName(f.Path))));
                }
                // Changed since (in the settings, or by another chat's agent): how they are now.
                var memory = Workspace.MemoryNow();
                if (memory != _toldMemory) prompt.Insert(0, Workspace.MemoryNews());
                // Agents that may not read AGENTS.md in their folder get it with a session's first message.
                if (!ChatCatalog.Entry(Agent).ReadsInstructions && !Workspace.Given(Conversation.SessionId).Contains(InstructionsMark))
                {
                    prompt.Insert(0, Workspace.InstructionsToSend());
                    given.Add(InstructionsMark);
                }
                prompt.Append(ChatHandoff.Preface(unseen, AuthorName));
                foreach (var quote in quotes)
                {
                    prompt.Append("The user selected this" + (quote.Page is { } page ? $" on page {page}" : "") + (quote.Label.Length == 0 ? "" : $" of {quote.Label}") + ":\n");
                    prompt.Append("> " + quote.Ref.Replace("\n", "\n> ") + "\n\n");
                }
                prompt.Append(ReadingSkills.PromptCalling(trimmed, _environment.CustomSkills) ?? trimmed);
                // Stopped while the agent started or its papers were made ready: it is not asked at all.
                lock (_lock)
                {
                    if (_stopping) throw new OperationCanceledException();
                    _asked = true;
                }
                _contextPending = false;
                _added = [];
                reached = true;
                await driver.Prompt([.. files, new PromptBlock.Text(prompt.ToString())]);
                arrived = true;
                _toldMemory = memory;
            }
            catch (Exception error)
            {
                // It may not have got them: said again with the next message.
                if (reached) _contextPending = true;
                // The user stopped it: what that broke is no failure of the agent's.
                if (!_stopping)
                {
                    var failure = error as ChatFailure ?? new ChatFailure(FailureKind.Other, error.Message, new FailureAction("retry"));
                    lock (_lock) _reducer.Apply(new ChatEvent.Failed(failure), answer);
                    if (failure.Kind is FailureKind.Crashed or FailureKind.NeedsSetup or FailureKind.NotInstalled) await StopAgent();
                }
            }
            finally { lock (_lock) _asked = false; }
            lock (_lock)
            {
                _reducer.Apply(new ChatEvent.TurnEnded(_stopping ? StopReason.Cancelled : StopReason.EndTurn), answer);
                // (The agent's own commands, "/compact", need say nothing.)
                if (arrived && !_stopping && !answer.HasWords && !answer.Blocks.OfType<ChatBlock.Error>().Any()
                    && (!trimmed.StartsWith('/') || ReadingSkills.PromptCalling(trimmed, _environment.CustomSkills) != null))
                    answer.Blocks.Add(new ChatBlock.Error(FailureKind.Empty, Loc.S("智能体没有给出回答")));
                // The model the agent reported, when the chat had left it to the agent.
                if (answer.Author is { } author)
                    answer.Author = author with { Model = author.Model ?? Conversation.Model, Effort = author.Effort ?? Conversation.Effort };
            }
            Save(answer);
            if (reached) RememberSession();
            if (arrived && Conversation.SessionId is { } session)
            {
                Workspace.RememberMemory(_toldMemory, session);
                if (given.Count > 0) Workspace.Remember(given, session);
            }
            // Another agent was chosen meanwhile: it takes over before the next message can be sent.
            if (Pending is { } next)
            {
                Pending = null;
                await PerformSwitch(next.Agent, next.Model, next.Effort);
            }
            bool goesOn;
            lock (_lock)
            {
                IsRunning = false;
                goesOn = _interrupted || (arrived && !_stopping);
            }
            Status = "";
            Raise(answer);
            Raise();
            if (_restartAfterTurn)
            {
                _restartAfterTurn = false;
                await StopAgent();
            }
            ScheduleIdleStop();
            return goesOn;
        }
        finally { _turn.Release(); }
    }

    /// <summary>A quick action (CHAT-10): shows its name, sends the skill's instruction with it.</summary>
    public Task Run(ReadingSkills.Skill skill)
    {
        if (skill.Action is not { } action) return Task.CompletedTask;
        var name = Loc.S(action);
        return Send(new Request(Request.For(skill, name), [], name));
    }

    /// <summary>How full the agent's context is, as it said with its last answer; null when it does not say.</summary>
    public (int Used, int Size)? ContextUsage
    {
        get
        {
            lock (_lock)
                return Messages.FindLast(m => m.Usage?.ContextUsed != null) is { Usage: { ContextUsed: { } used, ContextSize: { } size and > 0 } } last
                    && last.Author?.Agent == Conversation.Agent ? (used, size) : null;
        }
    }

    public async Task Cancel()
    {
        if (!IsRunning) return;
        bool asked;
        lock (_lock) { _stopping = true; asked = _asked; }
        // Not asked yet (the agent is starting, which can take many seconds): there is nothing to stop but the start.
        if (asked && _driver is { } driver) await driver.Cancel();
        else { await StopAgent(); Raise(); }
    }

    /// The user stopped the answer being written; and whether the agent has the question.
    volatile bool _stopping;
    bool _asked;

    public async Task Answer(string permissionId, PermissionAnswer answer)
    {
        ChatMessage? last;
        lock (_lock)
        {
            last = Messages.LastOrDefault();
            if (last != null) ChatReducer.Answered(permissionId, answer, last);
        }
        if (last != null) Raise(last);
        if (_driver is { } driver) await driver.Answer(permissionId, answer);
    }

    /// <summary>No panel shows the chat any more: its agent ends, but an answer being written is finished and kept first.</summary>
    public async Task Release()
    {
        if (IsRunning) CloseWhenDone = true;
        else await Close();
    }

    /// <summary>Shown again before it ended.</summary>
    public void Keep() => CloseWhenDone = false;

    /// <summary>The chat was left while answering: it ends after the answer.</summary>
    public bool CloseWhenDone { get; private set; }

    /// <summary>The chat was deleted: its agent stops and nothing more of it is saved.</summary>
    public async Task Discard()
    {
        _discarded = true;
        await Close();
    }

    public async Task Close()
    {
        CloseWhenDone = false;
        lock (_lock) _queue.Clear();
        _idle?.Cancel();
        if (IsRunning) await Cancel();
        await StopAgent();
        // A chat that was never sent to leaves nothing behind (its agent may have started early).
        if (!IsStarted) try { Directory.Delete(Workspace.Folder, true); } catch { }
    }

    void ScheduleIdleStop()
    {
        _idle?.Cancel();
        var idle = _idle = new CancellationTokenSource();
        _ = Task.Delay(IdleTimeout, idle.Token).ContinueWith(async t =>
        {
            if (!t.IsCanceled && !IsRunning) await StopAgent();
        }, TaskScheduler.Default);
    }

    void Save(ChatMessage message)
    {
        int position;
        string content;
        lock (_lock)
        {
            position = Messages.IndexOf(message);
            content = message.StoredContent;
        }
        if (position < 0) return;
        Store?.SaveChatMessage(new ChatMessageRecord(message.Id, Conversation.Id, position, message.Role, content, message.Date,
                                                       message.Author?.Agent, message.Author?.Model, message.Author?.Effort));
    }

    public void Rename(string title)
    {
        var clean = title.Trim();
        if (clean.Length == 0) return;
        Conversation = Conversation with { Title = clean };
        Store?.RenameChatConversation(Conversation.Id, clean);
        NameSession();
        Raise();
    }

    /// <summary>"Codex · gpt-5.2", for the handoff record.</summary>
    public static string AuthorName(ChatAuthor author)
    {
        var agent = Enum.TryParse<LocalAgent>(author.Agent, true, out var a)
            ? TranslationServiceCatalog.Service(a.ServiceId())?.DisplayName ?? a.Command() : author.Agent;
        var model = author.Model is { } m ? m[(m.LastIndexOf('/') + 1)..] : null;
        return model == null ? agent : $"{agent} · {model}";
    }

    /// <summary>The chat's title from its first message: its first line, at most 40 characters.</summary>
    public static string Title(string text, IReadOnlyList<ChatContextItem> quotes)
    {
        var source = text.Length == 0 ? quotes.FirstOrDefault()?.Ref ?? "" : text;
        var line = source.Split('\n', '\r').FirstOrDefault(l => l.Trim().Length > 0)?.Trim() ?? source.Trim();
        var elements = System.Globalization.StringInfo.GetTextElementEnumerator(line);
        var kept = new System.Text.StringBuilder();
        int count = 0;
        while (elements.MoveNext())
        {
            if (count == 40) return kept + "…";
            kept.Append(elements.GetTextElement());
            count++;
        }
        return kept.ToString();
    }

    /// <summary>The command (full path first) that continues this chat in a terminal, when the agent can.</summary>
    public (List<string> Command, string Folder)? TerminalCommand()
    {
        if (Conversation.SessionId is not { } id || ChatCatalog.Entry(Agent).ContinueCommand(id, Workspace.Folder) is not { } command
            || Executable(Agent) is not { } executable) return null;
        command[0] = executable;
        return (command, Workspace.Folder);
    }

    /// <summary>Where each agent's program is: found once (every state sent to the panel asks, and finding it reads
    /// folders).</summary>
    readonly Dictionary<LocalAgent, string?> _executables = [];

    string? Executable(LocalAgent agent)
    {
        lock (_executables)
        {
            if (_executables.TryGetValue(agent, out var found)) return found;
            return _executables[agent] = agent.Locate(_environment.CustomPaths.GetValueOrDefault(agent));
        }
    }
}

/// <summary>ACP adapters downloaded on the user's request (ChatAdapters.swift): Amp's, from the ACP registry's release.</summary>
public static class ChatAdapters
{
    public sealed record Adapter(LocalAgent Agent, string Name, string Version, string Repository, string License, string Archive, string Sha256, string Command);

    public static Adapter? For(LocalAgent agent) => agent == LocalAgent.Amp
        ? new Adapter(LocalAgent.Amp, "amp-acp", "0.13.0", "https://github.com/tao12345666333/amp-acp", "Apache-2.0",
            "https://github.com/tao12345666333/amp-acp/releases/download/v0.13.0/amp-acp-windows-x86_64.zip",
            "5bb7aad1f40f6a1c41a81dbb566bf550a00a627da41508b035cca8765a1422dd", "amp-acp.exe")
        : null;

    public static string FolderFor(Adapter adapter, string root) => Path.Combine(root, $"{adapter.Name}-{adapter.Version}");

    public static string? Installed(LocalAgent agent, string root) =>
        For(agent) is { } adapter && Path.Combine(FolderFor(adapter, root), adapter.Command) is var path && File.Exists(path) ? path : null;

    public static async Task<string> Install(LocalAgent agent, string root, CancellationToken cancel = default)
    {
        var adapter = For(agent) ?? throw new InvalidOperationException("no adapter");
        using var http = new HttpClient();
        var data = await http.GetByteArrayAsync(adapter.Archive, cancel);
        var digest = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(data)).ToLowerInvariant();
        if (digest != adapter.Sha256) throw new InvalidOperationException(Loc.S("下载的文件校验不符，已丢弃"));
        var folder = FolderFor(adapter, root);
        if (Directory.Exists(folder)) Directory.Delete(folder, true);
        Directory.CreateDirectory(folder);
        System.IO.Compression.ZipFile.ExtractToDirectory(new MemoryStream(data), folder, true);
        var executable = Path.Combine(folder, adapter.Command);
        if (!File.Exists(executable)) throw new InvalidOperationException(Loc.S("无法解压组件"));
        return executable;
    }

    public static void Remove(LocalAgent agent, string root)
    {
        if (For(agent) is { } adapter && Directory.Exists(FolderFor(adapter, root))) Directory.Delete(FolderFor(adapter, root), true);
    }
}
