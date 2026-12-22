using System.Text.Json.Nodes;
using System.Threading.Channels;
using Folio.Core.Agent;
using Folio.Core.Chat;
using Folio.Core.Translate.Services;
using UglyToad.PdfPig.Fonts.Standard14Fonts;
using UglyToad.PdfPig.Writer;
using UglyToad.PdfPig.Content;

namespace Folio.Core.Tests;

/// <summary>Replays a conversation recorded from a real agent (the macOS tests' fixtures): when the driver sends
/// something, the agent's records after the matching recorded message come back, with ids mapped.</summary>
sealed class ScriptedTransport : IChatTransport
{
    sealed record Record(bool Incoming, JsonNode Message);

    readonly Channel<string> _lines = Channel.CreateUnbounded<string>();
    readonly List<Record> _records;
    readonly HashSet<int> _consumed = [];
    readonly Dictionary<string, JsonNode> _ids = [];
    readonly object _lock = new();
    public List<JsonNode> Sent { get; } = [];
    public string Diagnostics { get; set; } = "";
    public ChannelReader<string> Lines => _lines.Reader;

    public ScriptedTransport(string fixture)
    {
        var path = Path.Combine(AppContext.BaseDirectory, "ChatFixtures", fixture + ".jsonl");
        _records = File.ReadAllLines(path).Where(l => l.Trim().Length > 0).Select(l => JsonNode.Parse(l)!)
            .Select(n => new Record(n["dir"]!.GetValue<string>() == "in", n["message"]!)).ToList();
        Emit(-1);
    }

    static string Key(JsonNode m)
    {
        if (m.At("method").Str() is { } method) return method;
        if (m.At("type").Str() is { } type)
        {
            if (type == "control_request") return "control:" + m.At("request").At("subtype").Str();
            if (type == "control_response") return "control_response:" + m.At("response").At("request_id").Str();
            if (type == "extension_ui_response") return "ui:" + m.At("id").Str();
            return type;
        }
        if (m.At("event").Str() is { } e) return "event:" + e;
        if (m.At("id") is { } id) return "response:" + (id.Str() ?? id.ToJsonString());
        return "?";
    }

    static string? RequestId(JsonNode m)
    {
        if (m.At("method") != null && m.At("id") is { } id) return id.Str() ?? id.ToJsonString();
        if (m.At("type").Str() == "control_request") return m.At("request_id").Str();
        if (m.At("type").Str() is { } type && type is not ("response" or "extension_ui_response") && m.At("id").Str() is { } s) return s;
        return null;
    }

    public void Send(string line)
    {
        var message = JsonNode.Parse(line)!;
        var key = Key(message);
        int match = -1;
        lock (_lock)
        {
            Sent.Add(message);
            for (int i = 0; i < _records.Count; i++)
                if (!_consumed.Contains(i) && _records[i].Incoming && Key(_records[i].Message) == key) { match = i; break; }
            if (match >= 0)
            {
                _consumed.Add(match);
                if (RequestId(_records[match].Message) is { } recorded && (message.At("id") ?? message.At("request_id")) is { } actual) _ids[recorded] = actual.DeepClone();
            }
        }
        if (match < 0) { Reject(message); return; }
        Emit(match);
    }

    void Emit(int index)
    {
        var output = new List<JsonNode>();
        lock (_lock)
            for (int next = index + 1; next < _records.Count && !_records[next].Incoming; next++)
                if (_consumed.Add(next)) output.Add(Mapped(_records[next].Message.DeepClone()));
        foreach (var m in output) _lines.Writer.TryWrite(m.ToJsonString());
    }

    JsonNode Mapped(JsonNode m)
    {
        if (m is not JsonObject o) return m;
        if (o["method"] == null && o["id"] is { } id && _ids.TryGetValue(id.Str() ?? id.ToJsonString(), out var actual)) o["id"] = actual.DeepClone();
        if (o["type"].Str() == "control_response" && o["response"] is JsonObject r && r["request_id"].Str() is { } rid && _ids.TryGetValue(rid, out var a)) r["request_id"] = a.DeepClone();
        if (o["type"].Str() == "response" && o["id"].Str() is { } pid && _ids.TryGetValue(pid, out var p)) o["id"] = p.DeepClone();
        return o;
    }

    void Reject(JsonNode m)
    {
        if (m.At("method") != null && m.At("id") is { } id)
            _lines.Writer.TryWrite(new JsonObject { ["jsonrpc"] = "2.0", ["id"] = id.DeepClone(), ["error"] = new JsonObject { ["code"] = -32601, ["message"] = "not recorded" } }.ToJsonString());
        else if (m.At("type").Str() is { } type && type != "extension_ui_response" && m.At("id") is { } cid)
            _lines.Writer.TryWrite(new JsonObject { ["type"] = "response", ["id"] = cid.DeepClone(), ["success"] = false, ["error"] = "not recorded" }.ToJsonString());
    }

    public void CloseInput() { }
    public void Terminate() => _lines.Writer.TryComplete();
    public void End() => _lines.Writer.TryComplete();
}

sealed class EventLog
{
    readonly List<ChatEvent> _events = [];
    public EventLog(IChatDriver driver) => driver.Events += e => { lock (_events) _events.Add(e); };
    public List<ChatEvent> All { get { lock (_events) return [.. _events]; } }
    public string Text => string.Concat(All.OfType<ChatEvent.MessageChunk>().Select(c => c.Text));
    public string Thoughts => string.Concat(All.OfType<ChatEvent.ThoughtChunk>().Select(c => c.Text));
    public List<ToolCall> Tools => All.OfType<ChatEvent.ToolStarted>().Select(t => t.Call).ToList();
    public List<PermissionRequest> Permissions => All.OfType<ChatEvent.Permission>().Select(p => p.Request).ToList();
    public IReadOnlyList<ConfigOption> Options => All.OfType<ChatEvent.Options>().LastOrDefault()?.List ?? [];
    public List<string> Sessions => All.OfType<ChatEvent.SessionStarted>().Select(s => s.Id).ToList();

    /// <summary>Answers every permission card, as the user would.</summary>
    public void Answering(IChatDriver driver, PermissionAnswer answer) =>
        driver.Events += e => { if (e is ChatEvent.Permission p) _ = Task.Run(() => driver.Answer(p.Request.Id, answer)); };
}

/// <summary>Each driver against a conversation recorded from the real agent (stage 0, 2026-12-01), as on macOS.</summary>
[Collection("chat replays")]
public class ChatReplayTests
{
    static readonly string Folder = "/tmp/folio-chat-test/ws";
    static readonly PromptBlock[] First = [new PromptBlock.Text("Read paper.md and tell me the BLEU score with page. Then create notes.txt containing x.")];
    static readonly PromptBlock[] Second = [new PromptBlock.Text("What was my first question? One sentence.")];

    public ChatReplayTests()
    {
        Directory.CreateDirectory(Folder);
        File.WriteAllText(Path.Combine(Folder, "paper.md"), "<!-- page 1 -->\nThe Transformer uses self-attention.\n<!-- page 2 -->\nIt reaches 28.4 BLEU on WMT14 En-De.\n");
    }

    static ChatSetup Setup(LocalAgent agent, ChatAccess access = ChatAccess.ReadOnly) => new(agent, "true", Folder) { Access = access };

    [Fact]
    public async Task CodexAnswersAndAsksBeforeWriting()
    {
        var transport = new ScriptedTransport("codex");
        var driver = new CodexDriver(Setup(LocalAgent.Codex), transport);
        var log = new EventLog(driver);
        log.Answering(driver, PermissionAnswer.Reject);
        await driver.Start();
        Assert.Equal(StopReason.EndTurn, await driver.Prompt(First));
        Assert.Contains("28.4", log.Text);
        var card = Assert.Single(log.Permissions);
        Assert.Equal(ToolKind.Execute, card.Call.Kind);
        Assert.Contains("notes.txt", card.Call.Title);
        Assert.Contains(transport.Sent, m => m.At("result").At("decision").Str() == "decline");
        var start = transport.Sent.First(m => m.At("method").Str() == "thread/start");
        Assert.Equal("read-only", start.At("params").At("sandbox").Str());
        Assert.Equal(StopReason.EndTurn, await driver.Prompt(Second));
        Assert.Contains("You asked me to read", log.Text);
        Assert.Equal(["01a2317a-f813-71f3-8194-9e3bd194455d"], log.Sessions);
        Assert.Contains(log.Options.First(o => o.Category == OptionCategory.Model).Choices, c => c.Value == "gpt-6.2-astra");
        await driver.Close();
    }

    [Fact]
    public async Task CodebuddyReadsWithoutAskingAndRefusesTheWrite()
    {
        var transport = new ScriptedTransport("acp-codebuddy");
        var driver = new AcpDriver(Setup(LocalAgent.Codebuddy), transport);
        var log = new EventLog(driver);
        log.Answering(driver, PermissionAnswer.Reject);
        await driver.Start();
        // CodeBuddy reports "cancelled" after a refusal although the user stopped nothing.
        Assert.Equal(StopReason.EndTurn, await driver.Prompt(First));
        var card = Assert.Single(log.Permissions);
        Assert.Equal(ToolKind.Edit, card.Call.Kind);
        Assert.Contains("notes.txt", card.Call.Title);
        Assert.Contains(transport.Sent, m => m.At("result").At("content").Str()?.Contains("28.4") == true);
        Assert.Equal(StopReason.EndTurn, await driver.Prompt(Second));
        Assert.Contains("Your first question", log.Text);
        Assert.NotEmpty(log.Thoughts);
        await driver.Close();
    }

    [Fact]
    public async Task GrokAsksBeforeRunningACommand()
    {
        var driver = new AcpDriver(Setup(LocalAgent.Grok), new ScriptedTransport("acp-grok"));
        var log = new EventLog(driver);
        log.Answering(driver, PermissionAnswer.Reject);
        await driver.Start();
        await driver.Prompt(First);
        Assert.Contains(log.Permissions, p => p.Call.Kind == ToolKind.Execute);
        Assert.Contains(log.Tools, t => t.Input == "paper.md");
        Assert.Equal(StopReason.EndTurn, await driver.Prompt(Second));
        Assert.Contains(log.Options.First(o => o.Category == OptionCategory.Model).Choices, c => c.Value == "grok-4.7");
        await driver.Close();
    }

    [Fact]
    public async Task AgyStreamsStepsAndAnswers()
    {
        var transport = new ScriptedTransport("agy");
        var driver = new AgyStreamDriver(Setup(LocalAgent.Antigravity), _ => transport);
        var log = new EventLog(driver);
        await driver.Start();
        Assert.Equal(StopReason.EndTurn, await driver.Prompt(First));
        Assert.Contains("28.4", log.Text);
        Assert.Contains(log.Tools, t => t.Kind == ToolKind.Read && t.Title.Contains("paper.md"));
        Assert.Contains(log.Tools, t => t.Kind == ToolKind.Edit);
        Assert.Equal(StopReason.EndTurn, await driver.Prompt(Second));
        Assert.Contains("Your first request", log.Text);
        Assert.Equal(["639f2e67-612e-4437-8825-1e5e525ab6c5"], log.Sessions);
        await driver.Close();
    }

    [Fact]
    public async Task PiStreamsToolsAndSettles()
    {
        var driver = new PiRpcDriver(Setup(LocalAgent.Pi), new ScriptedTransport("pi"));
        var log = new EventLog(driver);
        await driver.Start();
        Assert.Equal(StopReason.EndTurn, await driver.Prompt(First));
        Assert.Contains("28.4", log.Text);
        Assert.Contains(log.Tools, t => t.Kind == ToolKind.Read && t.Title.StartsWith("read"));
        Assert.Contains(log.Tools, t => t.Kind == ToolKind.Search);
        Assert.Equal(StopReason.EndTurn, await driver.Prompt(Second));
        Assert.Contains("You asked me to read", log.Text);
        Assert.Equal("deepseek/deepseek-flash", log.Options.First(o => o.Category == OptionCategory.Model).Current);
        Assert.Equal(["off", "low", "high", "max"], log.Options.First(o => o.Category == OptionCategory.Effort).Choices.Select(c => c.Value));
        await driver.Close();
    }

    [Fact]
    public async Task ClaudeSignedOutSaysSoAtStart()
    {
        var driver = new ClaudeStreamDriver(Setup(LocalAgent.Claude), new ScriptedTransport("claude-init"));
        var log = new EventLog(driver);
        var failure = await Assert.ThrowsAsync<ChatFailure>(driver.Start);
        Assert.Equal(FailureKind.NeedsSetup, failure.Kind);
        Assert.Equal(["claude"], failure.Action!.Command!);
        Assert.Equal(["low", "medium", "high", "xhigh", "max"], log.Options.First(o => o.Category == OptionCategory.Effort).Choices.Select(c => c.Value));
        await driver.Close();
    }

    [Fact]
    public async Task HermesWithoutProviderOffersItsSetup()
    {
        var driver = new AcpDriver(Setup(LocalAgent.Hermes), new ScriptedTransport("acp-hermes"));
        var failure = await Assert.ThrowsAsync<ChatFailure>(driver.Start);
        Assert.Equal(FailureKind.NeedsSetup, failure.Kind);
        Assert.Contains("No LLM provider configured", failure.Message);
        Assert.Equal(["hermes", "acp", "--setup"], failure.Action!.Command!);
        await driver.Close();
    }

    [Fact]
    public async Task GeminiRetiredLoginIsASetupProblem()
    {
        var driver = new AcpDriver(Setup(LocalAgent.Gemini), new ScriptedTransport("acp-gemini"));
        var failure = await Assert.ThrowsAsync<ChatFailure>(driver.Start);
        Assert.Equal(FailureKind.NeedsSetup, failure.Kind);
        Assert.Contains("Antigravity", failure.Message);
        await driver.Close();
    }

    [Fact]
    public async Task EndedAgentFailsTheTurn()
    {
        var transport = new ScriptedTransport("codex");
        var driver = new CodexDriver(Setup(LocalAgent.Codex), transport);
        await driver.Start();
        transport.Diagnostics = "Error: not logged in. Run codex login.";
        transport.End();
        await Task.Delay(100);
        var failure = await Assert.ThrowsAsync<ChatFailure>(() => driver.Prompt(First));
        Assert.Equal(FailureKind.NeedsSetup, failure.Kind);
        Assert.Equal(["codex", "login"], failure.Action!.Command!);
    }
}

public class ChatCatalogTests
{
    static ChatSetup Setup(LocalAgent agent, ChatAccess access = ChatAccess.ReadOnly, string? model = null, string? effort = null) =>
        new(agent, "true", "/tmp/ws") { Access = access, Model = model, Effort = effort };

    [Fact]
    public void EveryAgentHasAWayIn()
    {
        foreach (var agent in LocalAgents.All)
        {
            var entry = ChatCatalog.Entry(agent);
            Assert.Equal(agent, entry.Agent);
            Assert.True(entry.LaunchArguments(Setup(agent)).Count > 0 || entry.Driver == DriverKind.OneShot, agent.ToString());
        }
    }

    [Fact]
    public void ReadOnlyOverridesTheAgentsOwnApprovals()
    {
        Assert.Equal(["--permission-mode", "default", "agent", "stdio"], ChatCatalog.Entry(LocalAgent.Grok).LaunchArguments(Setup(LocalAgent.Grok)));
        Assert.Equal(["agent", "stdio"], ChatCatalog.Entry(LocalAgent.Grok).LaunchArguments(Setup(LocalAgent.Grok, ChatAccess.FollowAgent)));
        Assert.Equal(["--acp", "--permission-mode", "default"], ChatCatalog.Entry(LocalAgent.Codebuddy).LaunchArguments(Setup(LocalAgent.Codebuddy)));
        var pi = ChatCatalog.Entry(LocalAgent.Pi).LaunchArguments(Setup(LocalAgent.Pi));
        Assert.Equal("read,grep,find,ls", pi[pi.IndexOf("--tools") + 1]);
        Assert.StartsWith("--mode", ChatCatalog.Entry(LocalAgent.Antigravity).LaunchArguments(Setup(LocalAgent.Antigravity))[0]);
        Assert.Equal("read-only", ChatCatalog.Entry(LocalAgent.Deepseek).LaunchEnvironment(Setup(LocalAgent.Deepseek))["DSH_PERMISSION_MODE"]);
        Assert.False(ChatCatalog.Entry(LocalAgent.Deepseek).LaunchEnvironment(Setup(LocalAgent.Deepseek, ChatAccess.FollowAgent)).ContainsKey("DSH_PERMISSION_MODE"));
    }

    [Fact]
    public void ModelAndLevelGoWhereEachAgentTakesThem()
    {
        Assert.Equal(["--permission-mode", "default", "-m", "grok-4.7", "--reasoning-effort", "low", "agent", "stdio"],
            ChatCatalog.Entry(LocalAgent.Grok).LaunchArguments(Setup(LocalAgent.Grok, model: "grok-4.7", effort: "low")));
        Assert.DoesNotContain("--effort", ChatCatalog.Entry(LocalAgent.Antigravity).LaunchArguments(Setup(LocalAgent.Antigravity, model: "claude-sonnet-4-6", effort: "high")));
    }

    [Fact]
    public void ContinuingInTerminal()
    {
        Assert.Equal(["codex", "resume", "t1"], ChatCatalog.Entry(LocalAgent.Codex).ContinueCommand("t1", "/tmp/ws"));
        Assert.Null(ChatCatalog.Entry(LocalAgent.Deepseek).ContinueCommand("x", "/tmp/ws"));
        Assert.Equal("cat 'context/P1 - a.md'", CodexDriver.Command(JsonValue.Create("/bin/zsh -lc \"cat 'context/P1 - a.md'\"")));
    }

    [Fact]
    public async Task ReadingKindsPassAndOthersAsk()
    {
        var gate = new PermissionGate(ChatAccess.ReadOnly, _ => { });
        Assert.Equal(PermissionAnswer.AllowOnce, await gate.Decide(new PermissionRequest("1", new ToolCall("a", "Read", ToolKind.Read), [])));
        var write = gate.Decide(new PermissionRequest("2", new ToolCall("b", "Write", ToolKind.Edit), []));
        await Task.Delay(30);
        gate.Answer("2", PermissionAnswer.AllowForChat);
        Assert.Equal(PermissionAnswer.AllowForChat, await write);
        Assert.Equal(PermissionAnswer.AllowOnce, await gate.Decide(new PermissionRequest("3", new ToolCall("c", "Edit", ToolKind.Edit), [])));
        var run = gate.Decide(new PermissionRequest("4", new ToolCall("d", "rm", ToolKind.Execute), []));
        await Task.Delay(30);
        gate.CancelAll();
        Assert.Equal(PermissionAnswer.Cancelled, await run);
    }

    [Fact]
    public async Task FullAccessNeverAsks()
    {
        var asked = 0;
        var gate = new PermissionGate(ChatAccess.Full, _ => asked++);
        Assert.Equal(PermissionAnswer.AllowOnce, await gate.Decide(new PermissionRequest("1", new ToolCall("a", "rm -rf build", ToolKind.Execute), [])));
        Assert.Equal(PermissionAnswer.AllowOnce, await gate.Decide(new PermissionRequest("2", new ToolCall("b", "Write", ToolKind.Edit), [])));
        Assert.Equal(0, asked);
    }

    [Fact]
    public void SkillsAreTheMacOnes()
    {
        Assert.Equal(13, ReadingSkills.All.Count);
        Assert.Equal("explain-paper", ReadingSkills.All[0].Id);
        Assert.DoesNotContain(ReadingSkills.Actions(1), s => s.Id == "compare-papers");
        Assert.Contains(ReadingSkills.Actions(2), s => s.Id == "compare-papers");
        Assert.StartsWith("---\nname: explain-paper\n", ReadingSkills.All.First(s => s.Id == "explain-paper").Markdown);
    }

    [Fact]
    public void OneShotKeepsTheLatestTurns()
    {
        var turns = Enumerable.Range(1, 50).Select(i => new HistoryTurn($"question {i} " + new string('x', 400), $"answer {i}")).ToList();
        var message = OneShotDriver.Message("now", turns);
        Assert.Contains("question 50", message);
        Assert.DoesNotContain("question 1 ", message);
    }
}

public class ChatTranscriptTests
{
    [Fact]
    public void ReducerBuildsTheAnswer()
    {
        var reducer = new ChatReducer();
        var message = ChatMessage.New("assistant");
        var start = DateTime.UtcNow;
        reducer.Apply(new ChatEvent.ThoughtChunk("Let me "), message, start);
        reducer.Apply(new ChatEvent.ThoughtChunk("read it."), message, start);
        reducer.Apply(new ChatEvent.ToolStarted(new ToolCall("t1", "Read paper.md", ToolKind.Read, ToolStatus.InProgress)), message, start.AddSeconds(2));
        reducer.Apply(new ChatEvent.ToolUpdated(new ToolCallPatch("t1", Status: ToolStatus.Completed, Output: "28.4 BLEU")), message);
        reducer.Apply(new ChatEvent.MessageChunk("It reaches "), message);
        reducer.Apply(new ChatEvent.MessageChunk("28.4 BLEU [p.2]."), message);
        reducer.Apply(new ChatEvent.Permission(new PermissionRequest("p1", new ToolCall("t2", "rm x", ToolKind.Execute), [])), message);
        reducer.Apply(new ChatEvent.TurnEnded(StopReason.EndTurn), message);
        Assert.Equal(4, message.Blocks.Count);
        Assert.Equal(new ChatBlock.Thought("Let me read it.", 2), message.Blocks[0]);
        Assert.Equal(ToolStatus.Completed, Assert.IsType<ChatBlock.Tool>(message.Blocks[1]).Call.Status);
        Assert.Equal(new ChatBlock.Text("It reaches 28.4 BLEU [p.2]."), message.Blocks[2]);
        Assert.Equal(PermissionAnswer.Cancelled, Assert.IsType<ChatBlock.Permission>(message.Blocks[3]).Answer);
    }

    /// <summary>An answer cut short says why, once; a whole one says nothing.</summary>
    [Fact]
    public void AnAnswerThatIsNotWholeSaysSo()
    {
        List<ChatBlock> After(params StopReason[] reasons)
        {
            var reducer = new ChatReducer();
            var message = ChatMessage.New("assistant");
            message.IsStreaming = true;
            message.Blocks.Add(new ChatBlock.Text("A"));
            foreach (var reason in reasons) reducer.Apply(new ChatEvent.TurnEnded(reason), message);
            return message.Blocks;
        }
        Assert.Single(After(StopReason.EndTurn, StopReason.Cancelled));
        Assert.Equal([new ChatBlock.Text("A"), new ChatBlock.Stopped()], After(StopReason.Cancelled, StopReason.EndTurn));
        Assert.Equal(FailureKind.Other, Assert.IsType<ChatBlock.Error>(After(StopReason.MaxTokens)[1]).Kind);
        Assert.Equal(FailureKind.Other, Assert.IsType<ChatBlock.Error>(After(StopReason.MaxTurns)[1]).Kind);
        Assert.Equal(FailureKind.Refused, Assert.IsType<ChatBlock.Error>(After(StopReason.Refusal)[1]).Kind);
        Assert.Equal(new ChatBlock.Stopped(), ChatMessage.Decode(ChatMessage.Encode(new ChatBlock.Stopped())));
    }

    /// <summary>What the macOS app stores (sorted keys, Swift's JSONValue) reads back the same on Windows.</summary>
    [Fact]
    public void ReadsWhatTheMacStores()
    {
        const string stored = """{"blocks":[{"label":"P1","page":3,"text":"selected","type":"quote"},{"seconds":1.5,"text":"hmm","type":"thought"},{"call":{"id":"t","input":"a.md","kind":"read","locations":["/a.md"],"output":"x","status":"completed","title":"Read"},"type":"tool"},{"entries":[{"content":"Read","status":"completed"}],"type":"plan"},{"answer":"reject","call":{"id":"c","kind":"execute","status":"pending","title":"rm"},"id":"p","type":"permission"},{"labels":["BERT"],"type":"context"},{"text":"Answer [p.2]","type":"text"},{"kind":"needsSetup","message":"Please log in","type":"error"}],"usage":{"inputTokens":10,"outputTokens":2}}""";
        var message = ChatMessage.FromStored("m", "assistant", stored, DateTime.UtcNow);
        Assert.Equal(8, message.Blocks.Count);
        Assert.Equal(new ChatBlock.Quote("selected", 3, "P1"), message.Blocks[0]);
        Assert.Equal(PermissionAnswer.Reject, Assert.IsType<ChatBlock.Permission>(message.Blocks[4]).Answer);
        Assert.Equal(FailureKind.NeedsSetup, Assert.IsType<ChatBlock.Error>(message.Blocks[7]).Kind);
        Assert.Equal(10, message.Usage!.InputTokens);
        var again = ChatMessage.FromStored("m", "assistant", message.StoredContent, DateTime.UtcNow);
        Assert.Equal(message.Blocks.Count, again.Blocks.Count);
        Assert.Equal(Json.Encode(ChatMessage.Encode(message.Blocks[2])), Json.Encode(ChatMessage.Encode(again.Blocks[2])));
    }

    [Fact]
    public void CitationsAreFound()
    {
        var found = ChatCitation.All("""Scores reach 28.4 [p.2 "It reaches 28.4 BLEU"], see also [P2 p.5] and [p. 7] but not [1] or [p.x].""");
        Assert.Equal([new ChatCitation(null, 2, "It reaches 28.4 BLEU"), new ChatCitation("P2", 5, null), new ChatCitation(null, 7, null)], found);
    }

    [Fact]
    public void OwnSkillsAreImportedAndSkillsThatAreOffStayOut()
    {
        var root = Path.Combine(Path.GetTempPath(), "skills-" + Guid.NewGuid());
        var source = Path.Combine(root, "source", "My Skill");
        Directory.CreateDirectory(source);
        File.WriteAllText(Path.Combine(source, "SKILL.md"), "---\nname: Paper Quiz\ndescription: Asks the reader questions.\n---\n\nAsk three questions.");
        var own = ChatSkillLibrary.Import(source, Path.Combine(root, "Skills"));
        Assert.Equal(["paper-quiz"], own.Select(k => k.Id));
        Assert.Equal("Asks the reader questions.", own[0].Description);
        Directory.CreateDirectory(Path.Combine(root, "nothing"));
        Assert.Throws<ChatSkillLibrary.NoSkillException>(() => ChatSkillLibrary.Import(Path.Combine(root, "nothing"), Path.Combine(root, "Empty")));
        // Off skills are not listed; own skills are, with their description.
        var text = ChatWorkspace.Instructions([], [], "", ReadingSkills.All.Where(k => k.Id != "critical-review").ToList(), [("paper-quiz", "Asks the reader questions.")]);
        Assert.DoesNotContain("critical-review", text);
        // Folio's skills are found where they are, not listed; the user's own are named, by their folder. Without papers,
        // no citation rules either.
        Assert.Contains("- `paper-quiz`: Asks the reader questions.", text);
        Assert.Contains("Read one only when", text);
        Assert.DoesNotContain("folio-figure", text);
        Assert.DoesNotContain("Keep answers focused", text);
        Assert.DoesNotContain(ReadingSkills.Actions(1, false, new HashSet<string> { "figure-tour" }), k => k.Id == "figure-tour");
    }

    /// <summary>How to write a figure is in its skill: with that skill off, the instructions say nothing of figures.</summary>
    [Fact]
    public void FiguresAreLeftOutWithTheirSkillOff()
    {
        var paper = new ChatPaper("P1", "A", "Title", 3, "context/a.pdf", null, null, "context/a.json");
        var on = ChatWorkspace.Instructions([paper], [], "");
        var off = ChatWorkspace.Instructions([paper], [], "", ReadingSkills.All.Where(k => k.Id != "figure-tour").ToList());
        Assert.Contains("**Figures.**", on);
        Assert.DoesNotContain("**Figures.**", off);
        Assert.Contains("LaTeX", off);
    }

    [Fact]
    public void CitationListsAreSplit()
    {
        var found = ChatCitation.All("""框架 [p.1, p.5, p.6]。编码器 [P1 p.3; p.4 "frozen encoder"] 与 [pp. 2, 9] 以及 [P2 p.7, "a, b"]""");
        Assert.Equal([new ChatCitation(null, 1, null), new ChatCitation(null, 5, null), new ChatCitation(null, 6, null),
                      new ChatCitation("P1", 3, null), new ChatCitation("P1", 4, "frozen encoder"),
                      new ChatCitation(null, 2, null), new ChatCitation(null, 9, null), new ChatCitation("P2", 7, "a, b")], found);
    }

    [Fact]
    public void TitleFromFirstLine()
    {
        Assert.Equal("What is the main idea?", ChatSession.Title("What is the main idea?\nmore", []));
        Assert.Equal(41, ChatSession.Title(new string('长', 50), []).Length);
    }
}

public class ChatStorageTests
{
    static string TextPdf(params string[] pages)
    {
        var builder = new PdfDocumentBuilder();
        var font = builder.AddStandard14Font(Standard14Font.Helvetica);
        foreach (var text in pages)
        {
            var page = builder.AddPage(UglyToad.PdfPig.Content.PageSize.A4);
            page.AddText(text, 12, new UglyToad.PdfPig.Core.PdfPoint(50, 700), font);
        }
        var path = Path.Combine(Path.GetTempPath(), $"chat-{Guid.NewGuid():N}.pdf");
        File.WriteAllBytes(path, builder.Build());
        return path;
    }

    [Fact]
    public void ChatsAreFoundByPaperAndGoWithThem()
    {
        using var library = Library.Temporary();
        var a = Assert.IsType<CreateOutcome.Created>(library.CreateItem(new Metadata("A"))).ItemId;
        var b = Assert.IsType<CreateOutcome.Created>(library.CreateItem(new Metadata("B"))).ItemId;
        var onlyA = ChatConversationRecord.New("codex") with { Title = "about A" };
        var both = ChatConversationRecord.New("claude") with { Title = "A and B" };
        library.SaveChatConversation(onlyA);
        library.SaveChatConversation(both);
        library.SetChatContext([("item", a, "A")], onlyA.Id);
        library.SetChatContext([("item", a, "A"), ("item", b, "B")], both.Id);
        library.SaveChatMessage(new ChatMessageRecord(Guid.NewGuid().ToString(), onlyA.Id, 0, "user", """{"blocks":[{"type":"text","text":"BLEU?"}]}""", DateTime.UtcNow));
        Assert.Equal(new HashSet<string> { onlyA.Id, both.Id }, library.ChatConversationsAbout(a).Select(s => s.Conversation.Id).ToHashSet());
        Assert.Equal([both.Id], library.ChatConversationsAbout(b).Select(s => s.Conversation.Id));
        Assert.Equal([onlyA.Id], library.ChatConversations("BLEU").Select(s => s.Conversation.Id));
        library.TrashItems([a]);
        library.PurgeItems([a]);
        Assert.Null(library.ChatConversation(onlyA.Id));
        Assert.Empty(library.ChatMessages(onlyA.Id));
        Assert.NotNull(library.ChatConversation(both.Id));
    }

    [Fact]
    public void WorkspaceHasThePapersThemselves()
    {
        using var library = Library.Temporary();
        var id = Assert.IsType<CreateOutcome.Created>(library.CreateItem(new Metadata("Attention Is All You Need") { Authors = [new("Vaswani", "Ashish")], Year = 2017 })).ItemId;
        library.AddFiles([TextPdf("Self-attention replaces recurrence.", "It reaches 28.4 BLEU.")], id, false);
        library.SetNote("My note", id);
        var folder = Path.Combine(Path.GetTempPath(), $"chat-{Guid.NewGuid():N}");
        var workspace = new ChatWorkspace(folder, "zh-Hans");
        var papers = workspace.Prepare([new ChatContextItem("item", id, "Attention"), new ChatContextItem("selection", "28.4 BLEU", "Attention", 2, id)], library);
        var paper = Assert.Single(papers);
        Assert.Equal(2, paper.PageCount);
        // The document itself, not text taken out of it (CHAT-22).
        Assert.Equal("context/P1 - Attention Is All You Need.pdf", paper.DocumentFile);
        var copy = Path.Combine(folder, paper.DocumentFile!);
        Assert.Equal(File.ReadAllBytes(library.FilePath(library.Snapshot().FilesOf(id).First())), File.ReadAllBytes(copy));
        Assert.False(File.Exists(Path.ChangeExtension(copy, ".md")));
        Assert.NotNull(paper.NoteFile);
        var instructions = File.ReadAllText(Path.Combine(folder, "AGENTS.md"));
        Assert.Contains("**P1**: Attention Is All You Need (2 pages)", instructions);
        Assert.Contains("Simplified Chinese", instructions);
        Assert.Equal(instructions, File.ReadAllText(Path.Combine(folder, "CLAUDE.md")));
        Assert.True(File.Exists(Path.Combine(folder, ".agents", "skills", "figure-tour", "SKILL.md")));
        var manifest = ChatWorkspace.Manifest(papers, [new ChatContextItem("selection", "28.4 BLEU", "x", 2)]);
        Assert.Contains("P1: Attention Is All You Need — context/P1 - Attention Is All You Need.pdf", manifest);
        Assert.DoesNotContain("Self-attention replaces recurrence", manifest);
        Assert.Contains("The user selected on page 2: \"28.4 BLEU\"", manifest);
    }

    /// <summary>A paper's PDF goes with the message once per session, within what one message may carry.</summary>
    [Fact]
    public void DocumentsGoOncePerSessionAndWithinLimits()
    {
        using var library = Library.Temporary();
        var id = Assert.IsType<CreateOutcome.Created>(library.CreateItem(new Metadata("A"))).ItemId;
        library.AddFiles([TextPdf("one", "two")], id, false);
        var folder = Path.Combine(Path.GetTempPath(), $"chat-{Guid.NewGuid():N}");
        var workspace = new ChatWorkspace(folder);
        Directory.CreateDirectory(workspace.ContextFolder);
        // Text an earlier version extracted goes; what an agent wrote stays.
        File.WriteAllText(Path.Combine(workspace.ContextFolder, "P1 - A.md"), "old");
        File.WriteAllText(Path.Combine(workspace.ContextFolder, "notes.md"), "mine");
        var papers = workspace.Prepare([new ChatContextItem("item", id, "A")], library);
        Assert.False(File.Exists(Path.Combine(workspace.ContextFolder, "P1 - A.md")));
        Assert.True(File.Exists(Path.Combine(workspace.ContextFolder, "notes.md")));
        var file = Assert.Single(workspace.Attachments(papers, []));
        Assert.Equal((id, 2), (file.Id, file.PageCount));
        Assert.Empty(workspace.Given("s1"));
        workspace.Remember([id], "s1");
        Assert.Equal([id], workspace.Given("s1"));
        Assert.Empty(workspace.Given("s2"));
        Assert.Empty(workspace.Given(null));

        ChatAttachment[] mixed = [new("a", "", 60, 1), new("b", "", 60, 1), new("c", "", 40, 1), new("d", "", 0, ChatAttachment.ByteLimit)];
        Assert.Equal(["a", "c"], ChatAttachment.Fitting(mixed).Select(f => f.Id));

        // Inside the message over ACP and to Claude; a link for agents that take no documents; words alone for the rest.
        PromptBlock[] blocks = [new PromptBlock.File(file.Path, "P1.pdf"), new PromptBlock.Text("Read it.")];
        var encoded = Convert.ToBase64String(File.ReadAllBytes(file.Path));
        var embedded = AcpDriver.Content(blocks, true);
        Assert.Equal(encoded, embedded[0]!["resource"]!["blob"]!.GetValue<string>());
        Assert.Equal("text", embedded[1]!["type"]!.GetValue<string>());
        Assert.Equal("resource_link", AcpDriver.Content(blocks, false)[0]!["type"]!.GetValue<string>());
        var claude = ClaudeStreamDriver.Content(blocks);
        Assert.Equal("document", claude[0]!["type"]!.GetValue<string>());
        Assert.Equal(encoded, claude[0]!["source"]!["data"]!.GetValue<string>());
        Assert.Equal("Read it.", PromptBlock.PlainText(blocks));
    }

    [Fact]
    public void SelectionKeepsPageAndPaperWhenStored()
    {
        var item = new ChatContextItem("selection", "quoted \"text\"", "Attention", 4, "i1");
        Assert.Equal(item, ChatContextItem.FromRecord(new ChatContextRecord("c", 0, "selection", item.StoredRef, item.Label)));
        Assert.Equal("""{"item":"i1","page":4,"text":"quoted \"text\""}""", item.StoredRef);
    }
}

/// <summary>The thinking levels offered per model (CHAT-03): pi's own rule, and DeepSeek Harness's model patch.</summary>
public class ChatLevelTests
{
    [Fact]
    public void PiLevelsFollowTheModelsMap()
    {
        Assert.Empty(PiRpcDriver.ThinkingLevels(JsonNode.Parse("""{"reasoning": false}""")));
        Assert.Equal(["off", "minimal", "low", "medium", "high"], PiRpcDriver.ThinkingLevels(JsonNode.Parse("""{"reasoning": true}""")));
        var deepseek = JsonNode.Parse("""{"reasoning": true, "thinkingLevelMap": {"minimal": null, "low": null, "medium": null, "high": "high", "xhigh": null, "max": "max"}}""");
        Assert.Equal(["off", "high", "max"], PiRpcDriver.ThinkingLevels(deepseek));
    }

    [Fact]
    public void DeepseekModelGoesInAPatch()
    {
        var folder = Directory.CreateTempSubdirectory("folio-dsh-").FullName;
        try
        {
            var setup = new ChatSetup(LocalAgent.Deepseek, "dsh", folder);
            Assert.Empty(ChatCatalog.DeepseekPatch(setup));
            var arguments = ChatCatalog.DeepseekPatch(setup with { Model = "deepseek-v4-pro", Effort = "max" });
            Assert.Equal("--patch", arguments[0]);
            var yaml = File.ReadAllText(arguments[1]);
            Assert.Contains("model: deepseek-v4-pro", yaml);
            Assert.Contains("reasoningEffort: max", yaml);
            Assert.Contains("id: agent-default-model", yaml);
        }
        finally { Directory.Delete(folder, true); }
    }
}

/// <summary>A chat that moves between agents (CHAT-16), as ChatHandoffTests and ChatAgentStorageTests on macOS.</summary>
public class ChatAgentTests
{
    static ChatMessage Message(string role, string text, string? agent = null)
    {
        var message = ChatMessage.New(role);
        message.Blocks.Add(new ChatBlock.Thought("hidden", 1));
        message.Blocks.Add(new ChatBlock.Text(text));
        if (agent != null) message.Author = new ChatAuthor(agent, "gpt-5.2");
        return message;
    }

    [Fact]
    public void TurnsGoAlongWithTheirAuthorsButNotThinking()
    {
        var text = ChatHandoff.Preface([Message("user", "What is BLEU?"), Message("assistant", "A metric.", "codex")], a => $"{a.Agent} · {a.Model}");
        Assert.Contains("User: What is BLEU?", text);
        Assert.Contains("Assistant (codex · gpt-5.2): A metric.", text);
        Assert.DoesNotContain("hidden", text);
        Assert.EndsWith("The user now says:\n\n", text);
        Assert.Equal("", ChatHandoff.Preface([], _ => ""));
    }

    [Fact]
    public void LongConversationsKeepTheNewestTurnsWhole()
    {
        var old = string.Concat(Enumerable.Repeat("old ", 400));
        var recent = string.Concat(Enumerable.Repeat("new ", 100)) + "end";
        var text = ChatHandoff.Preface([Message("user", old), Message("assistant", old, "claude"), Message("user", "latest " + recent), Message("assistant", recent, "claude")],
            a => a.Agent, 1_400);
        Assert.Contains("latest " + recent, text);
        Assert.Contains(" […]", text);
        Assert.DoesNotContain(old.Trim(), text);
    }

    [Fact]
    public void AnswersRememberTheirAgentsAndEachAgentItsSession()
    {
        using var library = Library.Temporary();
        var chat = ChatConversationRecord.New("pi") with { Title = "switch" };
        library.SaveChatConversation(chat);
        library.SaveChatMessage(new ChatMessageRecord("m0", chat.Id, 0, "user", "{}", DateTime.UtcNow));
        library.SaveChatMessage(new ChatMessageRecord("m1", chat.Id, 1, "assistant", "{}", DateTime.UtcNow, "codex", "gpt-5.2"));
        library.SaveChatMessage(new ChatMessageRecord("m2", chat.Id, 2, "user", "{}", DateTime.UtcNow));
        library.SaveChatMessage(new ChatMessageRecord("m3", chat.Id, 3, "assistant", "{}", DateTime.UtcNow, "pi", null, "high"));
        library.SaveChatAgentSession(new ChatAgentSessionRecord(chat.Id, "codex", "t1", 2));
        library.SaveChatAgentSession(new ChatAgentSessionRecord(chat.Id, "codex", "t1", 4));

        Assert.Equal(["codex", "pi"], library.ChatConversations().First().Agents);
        Assert.Equal("gpt-5.2", library.ChatMessages(chat.Id)[1].Model);
        Assert.Equal([new ChatAgentSessionRecord(chat.Id, "codex", "t1", 4)], library.ChatAgentSessions(chat.Id));
        // A saved chat restores who wrote each answer.
        var session = new ChatSession(library, new ChatEnvironment(Path.GetTempPath()), chat);
        Assert.Equal(["codex", "pi"], session.Agents);
        library.DeleteChatConversation(chat.Id);
        Assert.Empty(library.ChatAgentSessions(chat.Id));
    }
}

/// <summary>Stopping an answer, with a stand-in for `claude`, as ClaudeSessionTests on macOS.</summary>
public class ChatStopTests
{
    [Fact]
    public async Task AnAnswerIsStopped()
    {
        if (!OperatingSystem.IsWindows()) return;
        var root = Directory.CreateTempSubdirectory("folio-stop-").FullName;
        var log = Path.Combine(root, "log");
        var command = Path.Combine(root, "claude.cmd");
        // Slow to start, and its answer has no end until it is interrupted.
        void StandIn(int slow)
        {
            File.WriteAllText(command, "@powershell -NoProfile -ExecutionPolicy Bypass -File \"%~dp0claude.ps1\"\r\n");
            File.WriteAllText(Path.Combine(root, "claude.ps1"), $$$$"""
                Start-Sleep {{{{slow}}}}
                while (($line = [Console]::In.ReadLine()) -ne $null) {
                  if ($line.Contains('control_request')) {
                    $id = [regex]::Match($line, '"request_id":"([^"]*)"').Groups[1].Value
                    [Console]::Out.WriteLine('{"type":"control_response","response":{"subtype":"success","request_id":"' + $id + '","response":{}}}')
                    if ($line.Contains('interrupt')) { [Console]::Out.WriteLine('{"type":"result","subtype":"error_during_execution","is_error":true,"result":"interrupted","session_id":"s"}') }
                  } elseif ($line.Contains('"type":"user"')) {
                    [IO.File]::AppendAllText('{{{{log}}}}', $line)
                    [Console]::Out.WriteLine('{"type":"system","subtype":"init","session_id":"s"}')
                    [Console]::Out.WriteLine('{"type":"assistant","message":{"id":"m","role":"assistant","content":[{"type":"text","text":"Half an answer"}]},"session_id":"s"}')
                  }
                }
                """);
        }
        async Task Until(Func<bool> done)
        {
            for (int i = 0; i < 600 && !done(); i++) await Task.Delay(50);
            Assert.True(done());
        }
        using var library = Library.Temporary();
        var environment = new ChatEnvironment(Path.Combine(root, "chats")) { CustomPaths = new Dictionary<LocalAgent, string> { [LocalAgent.Claude] = command } };
        var session = new ChatSession(library, environment, LocalAgent.Claude, null, null, []);
        try
        {
            StandIn(30);
            // What a panel is told while the agent starts: that it is running, or it offers no way to stop it.
            var told = false;
            void Listen(ChatSession s, ChatMessage? message) { if (message == null && s.IsRunning && s.Messages.Count == 2) told = true; }
            session.Changed += Listen;
            var started = DateTime.UtcNow;
            var early = session.Send("One");
            await Until(() => session.IsConnecting);
            await Task.Delay(500);
            Assert.True(told);
            session.Changed -= Listen;
            await session.Cancel();
            await early;
            Assert.True(DateTime.UtcNow - started < TimeSpan.FromSeconds(15), "it does not wait for the agent");
            Assert.Equal([new ChatBlock.Stopped()], session.Messages[^1].Blocks);
            Assert.False(session.IsRunning || session.IsConnecting);
            Assert.False(File.Exists(log), "never asked");

            StandIn(0);
            var late = session.Send("Two");
            await Until(() => session.Messages[^1].PlainText.Length > 0);
            await session.Cancel();
            await late;
            Assert.Equal([new ChatBlock.Text("Half an answer"), new ChatBlock.Stopped()], session.Messages[^1].Blocks);
            var kept = new ChatSession(library, environment, session.Conversation);
            Assert.Equal(session.Messages.Select(m => m.StoredContent), kept.Messages.Select(m => m.StoredContent));
        }
        finally
        {
            await session.Close();
            try { Directory.Delete(root, true); } catch { }
        }
    }
}

/// <summary>The library's chat (CHAT-17), as on macOS.</summary>
public class LibraryChatTests
{
    [Fact]
    public void LargeGroupGoesAsAList()
    {
        using var library = Library.Temporary();
        var group = library.CreateGroup("Big");
        var ids = Enumerable.Range(0, ChatWorkspace.WholeCollectionLimit + 1)
            .Select(i => Assert.IsType<CreateOutcome.Created>(library.CreateItem(new Metadata($"Paper {i}"))).ItemId).ToList();
        library.AddItems(ids, group.Id, false);
        var folder = Path.Combine(Path.GetTempPath(), $"chat-{Guid.NewGuid():N}");
        var papers = new ChatWorkspace(folder, "").Prepare([new ChatContextItem("group", group.Id, "Big")], library);
        Assert.Empty(papers);
        var list = File.ReadAllText(Path.Combine(folder, "context", "group-1 - Big.md"));
        Assert.Contains("13 papers", list);
        Assert.Contains("Paper 12", list);
        Assert.Contains(ids[0], list);
    }

    [Fact]
    public void TheLibraryHasItsOwnQuickActions()
    {
        var library = ReadingSkills.Actions(2, inLibrary: true).Select(s => s.Id).ToList();
        Assert.Contains("literature-review", library);
        Assert.Contains("compare-papers", library);
        Assert.DoesNotContain("explain-paper", library);
        Assert.DoesNotContain("literature-review", ReadingSkills.Actions(0, inLibrary: true).Select(s => s.Id));
        Assert.DoesNotContain("find-related", ReadingSkills.Actions(2).Select(s => s.Id));
        // One chat for both (CHAT-21): the library's until it has a paper, then those that read papers first.
        Assert.Equal(ReadingSkills.Actions(0, inLibrary: true), ReadingSkills.Offered(0));
        var offered = ReadingSkills.Offered(2).Select(s => s.Id).ToList();
        Assert.Equal(offered.Distinct(), offered);
        Assert.Contains("find-related", offered);
        Assert.True(offered.IndexOf("explain-paper") < offered.IndexOf("find-related"));
    }
}
