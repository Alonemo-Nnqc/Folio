using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Folio.Core.Agent;

namespace Folio.Core.Chat;

// Port of macos/.../FolioChat/ChatTranscript.swift and ReadingSkills.swift. The stored message JSON is the same on both
// platforms (chatMessage.content), so a library moved between them keeps its chats.

/// <summary>One part of a message.</summary>
public abstract record ChatBlock
{
    public sealed record Text(string Value) : ChatBlock;
    public sealed record Thought(string Value, double? Seconds) : ChatBlock;
    public sealed record Tool(ToolCall Call) : ChatBlock;
    public sealed record Plan(IReadOnlyList<PlanEntry> Entries) : ChatBlock;
    public sealed record Permission(string Id, ToolCall Call, PermissionAnswer? Answer) : ChatBlock;
    public sealed record Quote(string Value, int? Page, string? Label) : ChatBlock;
    public sealed record Context(IReadOnlyList<string> Labels) : ChatBlock;
    public sealed record Error(FailureKind Kind, string Message) : ChatBlock;
    /// <summary>The user stopped the answer here.</summary>
    public sealed record Stopped : ChatBlock;
}

/// <summary>Who wrote an answer (CHAT-16): a chat can move between agents, models and levels.</summary>
public sealed record ChatAuthor(string Agent, string? Model = null, string? Effort = null);

public sealed class ChatMessage(string id, string role)
{
    public string Id { get; } = id;
    public string Role { get; } = role;
    public List<ChatBlock> Blocks { get; set; } = [];
    public DateTime Date { get; init; } = DateTime.UtcNow;
    public ChatUsage? Usage { get; set; }
    public bool IsStreaming { get; set; }
    /// <summary>An answer's agent, model and level (CHAT-16).</summary>
    public ChatAuthor? Author { get; set; }

    public static ChatMessage New(string role) => new(Guid.NewGuid().ToString().ToUpperInvariant(), role);

    /// <summary>It says something (not only what was done, or that it failed).</summary>
    public bool HasWords => Blocks.Any(b => b is ChatBlock.Text t && !string.IsNullOrWhiteSpace(t.Value));

    /// <summary>The message's words only (for copying, history and search).</summary>
    public string PlainText => string.Join("\n\n", Blocks.Select(b => b switch
    {
        ChatBlock.Text t => t.Value,
        ChatBlock.Quote q => "> " + q.Value.Replace("\n", "\n> ") + (q.Page is { } p ? $" (p.{p})" : ""),
        _ => null,
    }).OfType<string>());

    static readonly Dictionary<PermissionAnswer, string> AnswerNames = new()
    {
        [PermissionAnswer.AllowOnce] = "allow_once", [PermissionAnswer.AllowForChat] = "allow_for_chat",
        [PermissionAnswer.Reject] = "reject", [PermissionAnswer.Cancelled] = "cancelled",
    };

    public static JsonObject Encode(ToolCall call)
    {
        var o = new JsonObject { ["id"] = call.Id, ["title"] = call.Title, ["kind"] = call.Kind.Name(), ["status"] = call.Status.Name() };
        if (call.Input != null) o["input"] = call.Input;
        if (call.Output != null) o["output"] = call.Output;
        if (call.Places.Count > 0) o["locations"] = new JsonArray([.. call.Places.Select(p => (JsonNode)JsonValue.Create(p))]);
        return o;
    }

    static ToolCall DecodeCall(JsonNode? v) => new(v.At("id").Str() ?? Guid.NewGuid().ToString(), v.At("title").Str() ?? "",
        ChatNames.Kind(v.At("kind").Str()), ChatNames.Status(v.At("status").Str()) ?? ToolStatus.Completed,
        v.At("input").Str(), v.At("output").Str(), v.At("locations").StringList());

    public static JsonObject Encode(ChatBlock block) => block switch
    {
        ChatBlock.Text t => new JsonObject { ["type"] = "text", ["text"] = t.Value },
        ChatBlock.Thought t => new JsonObject { ["type"] = "thought", ["text"] = t.Value, ["seconds"] = t.Seconds is { } s ? JsonValue.Create(s) : null },
        ChatBlock.Tool t => new JsonObject { ["type"] = "tool", ["call"] = Encode(t.Call) },
        ChatBlock.Plan p => new JsonObject { ["type"] = "plan", ["entries"] = new JsonArray([.. p.Entries.Select(e => (JsonNode)new JsonObject { ["content"] = e.Content, ["status"] = e.Status })]) },
        ChatBlock.Permission p => new JsonObject { ["type"] = "permission", ["id"] = p.Id, ["call"] = Encode(p.Call), ["answer"] = p.Answer is { } a ? AnswerNames[a] : null },
        ChatBlock.Quote q => new JsonObject { ["type"] = "quote", ["text"] = q.Value, ["page"] = q.Page, ["label"] = q.Label },
        ChatBlock.Context c => new JsonObject { ["type"] = "context", ["labels"] = new JsonArray([.. c.Labels.Select(l => (JsonNode)JsonValue.Create(l))]) },
        ChatBlock.Error e => new JsonObject { ["type"] = "error", ["kind"] = ChatFailure.Name(e.Kind), ["message"] = e.Message },
        ChatBlock.Stopped => new JsonObject { ["type"] = "stopped" },
        _ => new JsonObject(),
    };

    public static ChatBlock? Decode(JsonNode? v) => v.At("type").Str() switch
    {
        "text" => new ChatBlock.Text(v.At("text").Str() ?? ""),
        "thought" => new ChatBlock.Thought(v.At("text").Str() ?? "", v.At("seconds") is JsonValue s && s.GetValueKind() == JsonValueKind.Number ? s.GetValue<double>() : 0),
        "tool" => new ChatBlock.Tool(DecodeCall(v.At("call"))),
        "plan" => new ChatBlock.Plan(v.At("entries").Items().Select(e => new PlanEntry(e.At("content").Str() ?? "", e.At("status").Str() ?? "pending")).ToList()),
        // A card stored while waiting was never answered: Folio closed meanwhile.
        "permission" => new ChatBlock.Permission(v.At("id").Str() ?? "", DecodeCall(v.At("call")),
            AnswerNames.FirstOrDefault(p => p.Value == v.At("answer").Str()) is { Value: not null } found ? found.Key : PermissionAnswer.Cancelled),
        "quote" => new ChatBlock.Quote(v.At("text").Str() ?? "", v.At("page").Int(), v.At("label").Str()),
        "context" => new ChatBlock.Context(v.At("labels").StringList()),
        "error" => new ChatBlock.Error(ChatFailure.KindOf(v.At("kind").Str()), v.At("message").Str() ?? ""),
        "stopped" => new ChatBlock.Stopped(),
        _ => null,
    };

    /// <summary>The stored JSON: {"blocks": [...], "usage": {...}}.</summary>
    JsonObject? UsageJson()
    {
        if (Usage is not { } u) return null;
        var usage = new JsonObject();
        if (u.InputTokens is { } i) usage["inputTokens"] = i;
        if (u.OutputTokens is { } ou) usage["outputTokens"] = ou;
        if (u.ContextUsed is { } cu) usage["contextUsed"] = cu;
        if (u.ContextSize is { } cs) usage["contextSize"] = cs;
        return usage;
    }

    public string StoredContent
    {
        get
        {
            var o = new JsonObject { ["blocks"] = new JsonArray([.. Blocks.Select(b => (JsonNode)Encode(b))]) };
            if (UsageJson() is { } usage) o["usage"] = usage;
            return Json.Encode(o);
        }
    }

    public static ChatMessage FromStored(string id, string role, string content, DateTime date)
    {
        JsonNode? value = null;
        try { value = JsonNode.Parse(content); } catch { }
        var message = new ChatMessage(id, role) { Date = date };
        message.Blocks = value.At("blocks").Items().Select(Decode).OfType<ChatBlock>().ToList();
        if (value.At("usage") is { } usage)
            message.Usage = new ChatUsage(usage.At("inputTokens").Int(), usage.At("outputTokens").Int(), usage.At("contextUsed").Int(), usage.At("contextSize").Int());
        return message;
    }

    /// <summary>What the transcript renderer takes: the stored blocks with id, role, streaming, and an error's button.</summary>
    public JsonObject TranscriptJson(Func<FailureKind, string?> errorAction)
    {
        var blocks = new JsonArray();
        foreach (var block in Blocks)
        {
            var o = Encode(block);
            if (block is ChatBlock.Error e) o["action"] = errorAction(e.Kind);
            blocks.Add(o);
        }
        var result = new JsonObject { ["id"] = Id, ["role"] = Role, ["blocks"] = blocks, ["streaming"] = IsStreaming };
        if (UsageJson() is { } usage) result["usage"] = usage;
        // How long it has been under way.
        if (IsStreaming) result["since"] = new DateTimeOffset(Date).ToUnixTimeMilliseconds();
        if (Author is { } author) result["author"] = new JsonObject { ["agent"] = author.Agent, ["model"] = author.Model, ["effort"] = author.Effort };
        return result;
    }
}

/// <summary>Folds a driver's events into the message being written.</summary>
public sealed class ChatReducer
{
    DateTime? _thoughtStarted;

    public void Apply(ChatEvent e, ChatMessage message, DateTime? now = null)
    {
        var time = now ?? DateTime.UtcNow;
        var blocks = message.Blocks;
        switch (e)
        {
            case ChatEvent.MessageChunk chunk:
                CloseThought(message, time);
                if (blocks.Count > 0 && blocks[^1] is ChatBlock.Text previous) blocks[^1] = new ChatBlock.Text(previous.Value + chunk.Text);
                else if (chunk.Text.Length > 0) blocks.Add(new ChatBlock.Text(chunk.Text));
                break;
            case ChatEvent.ThoughtChunk thought:
                if (blocks.Count > 0 && blocks[^1] is ChatBlock.Thought { Seconds: null } open) blocks[^1] = new ChatBlock.Thought(open.Value + thought.Text, null);
                else if (thought.Text.Trim().Length > 0) { _thoughtStarted = time; blocks.Add(new ChatBlock.Thought(thought.Text, null)); }
                break;
            case ChatEvent.ToolStarted started:
                CloseThought(message, time);
                var index = blocks.FindIndex(b => b is ChatBlock.Tool t && t.Call.Id == started.Call.Id);
                if (index >= 0) blocks[index] = new ChatBlock.Tool(started.Call); else blocks.Add(new ChatBlock.Tool(started.Call));
                break;
            case ChatEvent.ToolUpdated updated:
                for (int i = 0; i < blocks.Count; i++)
                {
                    if (blocks[i] is ChatBlock.Tool tool && tool.Call.Id == updated.Patch.Id) blocks[i] = new ChatBlock.Tool(updated.Patch.AppliedTo(tool.Call));
                    else if (blocks[i] is ChatBlock.Permission card && card.Call.Id == updated.Patch.Id) blocks[i] = card with { Call = updated.Patch.AppliedTo(card.Call) };
                }
                break;
            case ChatEvent.Plan plan:
                var at = blocks.FindIndex(b => b is ChatBlock.Plan);
                if (at >= 0) blocks[at] = new ChatBlock.Plan(plan.Entries); else blocks.Add(new ChatBlock.Plan(plan.Entries));
                break;
            case ChatEvent.Permission request:
                CloseThought(message, time);
                blocks.Add(new ChatBlock.Permission(request.Request.Id, request.Request.Call, null));
                break;
            case ChatEvent.Usage usage:
                var merged = message.Usage ?? new ChatUsage();
                message.Usage = new ChatUsage(usage.Value.InputTokens ?? merged.InputTokens, usage.Value.OutputTokens ?? merged.OutputTokens,
                                              usage.Value.ContextUsed ?? merged.ContextUsed, usage.Value.ContextSize ?? merged.ContextSize);
                break;
            case ChatEvent.Failed failed:
                CloseThought(message, time);
                blocks.Add(new ChatBlock.Error(failed.Failure.Kind, failed.Failure.Message));
                break;
            case ChatEvent.TurnEnded ended:
                CloseThought(message, time);
                // Said once, by the first word of the end: an answer that is not whole does not pass for one that is.
                if (message.IsStreaming && ended.Reason switch
                {
                    StopReason.Cancelled => new ChatBlock.Stopped(),
                    StopReason.MaxTokens => new ChatBlock.Error(FailureKind.Other, Loc.S("回答达到长度上限，没有写完")),
                    StopReason.MaxTurns => new ChatBlock.Error(FailureKind.Other, Loc.S("智能体达到这次回答的步骤上限，没有做完")),
                    StopReason.Refusal => new ChatBlock.Error(FailureKind.Refused, Loc.S("智能体拒绝回答这个问题")),
                    _ => (ChatBlock?)null,
                } is { } note) blocks.Add(note);
                message.IsStreaming = false;
                for (int i = 0; i < blocks.Count; i++)
                {
                    if (blocks[i] is ChatBlock.Permission { Answer: null } waiting) blocks[i] = waiting with { Answer = PermissionAnswer.Cancelled };
                    if (blocks[i] is ChatBlock.Tool { Call.Status: ToolStatus.Pending or ToolStatus.InProgress } running)
                        blocks[i] = new ChatBlock.Tool(running.Call with { Status = ToolStatus.Completed });
                }
                break;
        }
    }

    public static void Answered(string id, PermissionAnswer answer, ChatMessage message)
    {
        for (int i = 0; i < message.Blocks.Count; i++)
            if (message.Blocks[i] is ChatBlock.Permission card && card.Id == id) message.Blocks[i] = card with { Answer = answer };
    }

    void CloseThought(ChatMessage message, DateTime now)
    {
        if (message.Blocks.Count == 0 || message.Blocks[^1] is not ChatBlock.Thought { Seconds: null } open) return;
        var seconds = _thoughtStarted is { } start ? Math.Max(0, (now - start).TotalSeconds) : 0;
        message.Blocks[^1] = new ChatBlock.Thought(open.Value, Math.Round(seconds * 10) / 10);
        _thoughtStarted = null;
    }
}

/// <summary>Page citations in an answer (`[p.5]`, `[p.5 "quote"]`, `[P2 p.5 "quote"]`, several in one pair of brackets as
/// `[p.1, p.5]` or `[P1 p.2; P2 p.7]`), as ChatCitation in Swift and citationPattern in shared/agent-chat.</summary>
public sealed record ChatCitation(string? Paper, int Page, string? Quote)
{
    const string Item = @"(?:P\d+\s+)?(?:pp?\.\s?|page\s)\d+(?:\s*[–-]\s*\d+)?(?:[,;]?\s*[""“][^""”]{1,300}[""”])?";
    const string More = @"(?:P\d+\s+)?(?:(?:pp?\.\s?|page\s)?\d+)(?:\s*[–-]\s*\d+)?(?:[,;]?\s*[""“][^""”]{1,300}[""”])?";
    public const string Pattern = @"\[" + Item + @"(?:\s*[,;，；、]\s*" + More + @")*\]";
    static readonly Regex Place = new(@"^(?:(P\d+)\s+)?(?:pp?\.\s?|page\s)?(\d+)(?:\s*[–-]\s*\d+)?(?:\s*[""“]([^""”]{1,300})[""”])?$", RegexOptions.IgnoreCase);
    static readonly Regex QuoteOnly = new(@"^[""“]([^""”]{1,300})[""”]$");

    public static List<ChatCitation> All(string text) => Regex.Matches(text, Pattern, RegexOptions.IgnoreCase)
        .SelectMany(m => Places(m.Value)).ToList();

    /// <summary>The places of one bracketed citation; a place without a paper label takes the one before it.</summary>
    static List<ChatCitation> Places(string citation)
    {
        var inner = citation[1..^1];
        var parts = new List<string>();
        var current = new System.Text.StringBuilder();
        bool quoted = false;
        foreach (var c in inner)
        {
            if (c == '"') quoted = !quoted;
            else if (c == '“') quoted = true;
            else if (c == '”') quoted = false;
            if (!quoted && ",;，；、".Contains(c)) { parts.Add(current.ToString()); current.Clear(); continue; }
            current.Append(c);
        }
        parts.Add(current.ToString());
        var result = new List<ChatCitation>();
        string? label = null;
        foreach (var raw in parts)
        {
            var part = raw.Trim();
            if (QuoteOnly.Match(part) is { Success: true } q && result.Count > 0)
            {
                if (result[^1].Quote == null) result[^1] = result[^1] with { Quote = q.Groups[1].Value };
                continue;
            }
            var m = Place.Match(part);
            if (!m.Success) continue;
            if (m.Groups[1].Success) label = m.Groups[1].Value.ToUpperInvariant();
            result.Add(new ChatCitation(label, int.Parse(m.Groups[2].Value), m.Groups[3].Success ? m.Groups[3].Value : null));
        }
        return result;
    }
}

/// <summary>The reading skills every chat gets (CHAT-10), read from shared/agent-chat/reading-skills.json.</summary>
public static class ReadingSkills
{
    /// <summary>Place: where its quick action is offered — "reader", "library" (CHAT-17) or "both".</summary>
    public sealed record Skill(string Id, string Description, string Body, string? Action, bool NeedsSeveralPapers, string Place = "both")
    {
        public string Markdown => $"---\nname: {Id}\ndescription: {Description}\n---\n\n{Body}\n";
    }

    static readonly Lazy<(string Rule, string General, List<Skill> Skills)> Loaded = new(() =>
    {
        using var stream = typeof(ReadingSkills).Assembly.GetManifestResourceStream("reading-skills.json")!;
        var root = JsonNode.Parse(stream);
        var skills = root.At("skills").Items().Select(s => new Skill(s.At("id").Str()!, s.At("description").Str()!, s.At("body").Str()!,
            s.At("action").Str(), s.At("needsSeveralPapers").Bool() == true, s.At("place").Str() ?? "both")).ToList();
        return (root.At("citationRule").Str()!, root.At("generalRule").Str() ?? "", skills);
    });

    public static string CitationRule => Loaded.Value.Rule;
    /// <summary>The same for a chat without papers: only what still applies.</summary>
    public static string GeneralRule => Loaded.Value.General;
    public static IReadOnlyList<Skill> All => Loaded.Value.Skills;

    /// <summary>Quick actions for a chat with this many papers: in the reader's chat, or the library's.</summary>
    public static List<Skill> Actions(int paperCount, bool inLibrary = false, IReadOnlySet<string>? disabled = null) => All.Where(s => s.Action != null
        && disabled?.Contains(s.Id) != true && (!s.NeedsSeveralPapers || paperCount > 1)
        && (s.Place == "both" || (s.Place == "library") == inLibrary)).ToList();

    /// <summary>Quick actions for the chat as it is (CHAT-21): about no paper yet, the library's; about papers, those that
    /// read them first, then the library's.</summary>
    public static List<Skill> Offered(int paperCount, IReadOnlySet<string>? disabled = null)
    {
        var library = Actions(paperCount, true, disabled);
        if (paperCount == 0) return library;
        var reading = Actions(paperCount, false, disabled);
        return [.. reading, .. library.Where(s => !reading.Contains(s))];
    }

    public static string Prompt(Skill skill) => $"Use the {skill.Id} skill (.agents/skills/{skill.Id}/SKILL.md).";

    /// <summary>What is sent for a message that starts with a skill ("/paper-quiz about section 3"): agents have their own
    /// ways to call one, some have none, and some answer without reading its file, so the skill itself goes along
    /// (`folders`: the user's skills). Null for any other message. As on macOS.</summary>
    public static string? PromptCalling(string text, IReadOnlyList<string> folders)
    {
        text = text.Trim();
        if (!text.StartsWith('/')) return null;
        var name = new string(text.Skip(1).TakeWhile(c => !char.IsWhiteSpace(c)).ToArray());
        var folder = folders.FirstOrDefault(f => Path.GetFileName(f.TrimEnd('\\', '/')) == name);
        var file = folder == null ? null : Path.Combine(folder, "SKILL.md");
        if (name.Length == 0 || file == null || !File.Exists(file)) return null;
        var skill = File.ReadAllText(file);
        var request = text[(name.Length + 1)..].Trim();
        var place = $".agents/skills/{name}";
        // A very long one is left to the agent to read.
        var use = System.Text.Encoding.UTF8.GetByteCount(skill) > 40_000 ? $"Use the {name} skill: read {place}/SKILL.md and follow it."
            : $"Use the {name} skill. This is its SKILL.md; the files it mentions are in {place}/, read them where it says so.\n\n<skill name=\"{name}\">\n{skill}\n</skill>";
        return use + (request.Length == 0 ? "" : "\n\n" + request);
    }
}
