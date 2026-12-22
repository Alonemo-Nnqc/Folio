using System.Text.Json.Nodes;
using Folio.Core.Translate.Services;

namespace Folio.Core.Chat;

// Port of macos/.../FolioChat/ChatEvent.swift: the reading chat's one vocabulary (CHAT-04), in the shape of the Agent
// Client Protocol's session updates. Every driver turns its agent's protocol into these.

public enum ToolKind { Read, Edit, Delete, Move, Search, Execute, Think, Fetch, SwitchMode, Other }
public enum ToolStatus { Pending, InProgress, Completed, Failed }

public static class ChatNames
{
    public static ToolKind Kind(string? value) => value switch
    {
        "read" => ToolKind.Read, "edit" => ToolKind.Edit, "delete" => ToolKind.Delete, "move" => ToolKind.Move,
        "search" => ToolKind.Search, "execute" => ToolKind.Execute, "think" => ToolKind.Think, "fetch" => ToolKind.Fetch,
        "switch_mode" => ToolKind.SwitchMode, _ => ToolKind.Other,
    };

    public static string Name(this ToolKind kind) => kind switch
    {
        ToolKind.SwitchMode => "switch_mode",
        _ => kind.ToString().ToLowerInvariant(),
    };

    /// <summary>Kinds that only look at things: allowed without asking in a read-only chat.</summary>
    public static bool OnlyReads(this ToolKind kind) => kind is ToolKind.Read or ToolKind.Search or ToolKind.Think or ToolKind.Fetch;

    public static ToolStatus? Status(string? value) => value switch
    {
        "pending" => ToolStatus.Pending, "in_progress" => ToolStatus.InProgress, "completed" => ToolStatus.Completed,
        "failed" => ToolStatus.Failed, _ => null,
    };

    public static string Name(this ToolStatus status) => status switch
    {
        ToolStatus.InProgress => "in_progress",
        _ => status.ToString().ToLowerInvariant(),
    };
}

public sealed record ToolCall(string Id, string Title, ToolKind Kind = ToolKind.Other, ToolStatus Status = ToolStatus.Pending,
                              string? Input = null, string? Output = null, IReadOnlyList<string>? Locations = null)
{
    public IReadOnlyList<string> Places => Locations ?? [];
    public const int OutputLimit = 4000;

    public static string? Shortened(string? text) =>
        string.IsNullOrEmpty(text) ? null : text.Length > OutputLimit ? text[..OutputLimit] + "\n…" : text;
}

/// <summary>A change to a tool call already shown: only the fields given change.</summary>
public sealed record ToolCallPatch(string Id, string? Title = null, ToolKind? Kind = null, ToolStatus? Status = null,
                                   string? Input = null, string? Output = null, IReadOnlyList<string>? Locations = null)
{
    public ToolCall AppliedTo(ToolCall call) => call with
    {
        Title = string.IsNullOrEmpty(Title) ? call.Title : Title,
        Kind = Kind is { } kind && (kind != ToolKind.Other || call.Kind == ToolKind.Other) ? kind : call.Kind,
        Status = Status ?? call.Status,
        Input = Input ?? call.Input,
        Output = Output != null ? ToolCall.Shortened(Output) : call.Output,
        Locations = Locations is { Count: > 0 } ? Locations : call.Locations,
    };
}

public sealed record PlanEntry(string Content, string Status);
public sealed record ChatCommand(string Name, string Description, string? Hint = null);

public enum OptionCategory { Model, Effort, Mode, Other }
/// <summary>A choice of an option; for a model, <c>Levels</c> are the thinking levels the agent states for it (null: it
/// does not say; empty: none).</summary>
public sealed record OptionChoice(string Value, string Name, string? Description = null, IReadOnlyList<string>? Levels = null);
public sealed record ConfigOption(string Id, string Name, OptionCategory Category, string? Current, IReadOnlyList<OptionChoice> Choices);

public enum PermissionKind { AllowOnce, AllowAlways, RejectOnce, RejectAlways }
public sealed record PermissionOption(string Id, string Name, PermissionKind Kind)
{
    public static PermissionKind? KindOf(string? value) => value switch
    {
        "allow_once" => PermissionKind.AllowOnce, "allow_always" => PermissionKind.AllowAlways,
        "reject_once" => PermissionKind.RejectOnce, "reject_always" => PermissionKind.RejectAlways, _ => null,
    };
}

public sealed record PermissionRequest(string Id, ToolCall Call, IReadOnlyList<PermissionOption> Options)
{
    public static List<PermissionOption> StandardOptions() =>
        [new("allow_once", "allow_once", PermissionKind.AllowOnce), new("allow_always", "allow_always", PermissionKind.AllowAlways),
         new("reject_once", "reject_once", PermissionKind.RejectOnce)];
}

public enum PermissionAnswer { AllowOnce, AllowForChat, Reject, Cancelled }

public sealed record ChatUsage(int? InputTokens = null, int? OutputTokens = null, int? ContextUsed = null, int? ContextSize = null);

public enum StopReason { EndTurn, MaxTokens, MaxTurns, Refusal, Cancelled }

public enum FailureKind { NeedsSetup, RateLimited, OutOfCredits, ModelUnavailable, Refused, NotInstalled, Crashed, /* the turn ended without a word */ Empty, Other }

/// <summary>What the user can do about a failure: a command in a terminal, the settings, or trying again.</summary>
public sealed record FailureAction(string Type, IReadOnlyList<string>? Command = null, string? Title = null);

/// <summary>Why the agent could not go on (ChatFailure in Swift).</summary>
public sealed class ChatFailure(FailureKind kind, string message, FailureAction? action = null) : Exception(message)
{
    public FailureKind Kind { get; set; } = kind;
    public FailureAction? Action { get; } = action;

    public static string Name(FailureKind kind) => kind switch
    {
        FailureKind.NeedsSetup => "needsSetup", FailureKind.RateLimited => "rateLimited", FailureKind.OutOfCredits => "outOfCredits",
        FailureKind.ModelUnavailable => "modelUnavailable", FailureKind.Refused => "refused", FailureKind.NotInstalled => "notInstalled",
        FailureKind.Crashed => "crashed", FailureKind.Empty => "empty", _ => "other",
    };

    public static FailureKind KindOf(string? name) =>
        Enum.GetValues<FailureKind>().FirstOrDefault(k => Name(k) == name, FailureKind.Other);
}

/// <summary>A driver's events (ChatEvent in Swift).</summary>
public abstract record ChatEvent
{
    public sealed record SessionStarted(string Id) : ChatEvent;
    public sealed record MessageChunk(string Text) : ChatEvent;
    public sealed record ThoughtChunk(string Text) : ChatEvent;
    public sealed record ToolStarted(ToolCall Call) : ChatEvent;
    public sealed record ToolUpdated(ToolCallPatch Patch) : ChatEvent;
    public sealed record Plan(IReadOnlyList<PlanEntry> Entries) : ChatEvent;
    public sealed record Commands(IReadOnlyList<ChatCommand> List) : ChatEvent;
    public sealed record Options(IReadOnlyList<ConfigOption> List) : ChatEvent;
    public sealed record Permission(PermissionRequest Request) : ChatEvent;
    public sealed record Usage(ChatUsage Value) : ChatEvent;
    public sealed record Status(string Text) : ChatEvent;
    public sealed record TurnEnded(StopReason Reason) : ChatEvent;
    public sealed record Failed(ChatFailure Failure) : ChatEvent;
}

/// <summary>What the user sends: words, PDFs that go to the agent whole where its protocol takes documents (the words name
/// them too, for agents that open them themselves), images.</summary>
public abstract record PromptBlock
{
    public sealed record Text(string Value) : PromptBlock;
    public sealed record File(string Path, string Name) : PromptBlock;
    public sealed record Image(byte[] Data, string MimeType) : PromptBlock;

    /// <summary>The words, for agents that take only text (they name the files).</summary>
    public static string PlainText(IEnumerable<PromptBlock> blocks) => string.Join("\n\n", blocks.OfType<Text>().Select(t => t.Value));
}

/// <summary>Full (the default): everything runs without asking. ReadOnly: reading runs, the rest asks. FollowAgent: the
/// agent's own settings decide.</summary>
public enum ChatAccess { ReadOnly, FollowAgent, Full }

public sealed record McpServerSpec(string Name, string Command, IReadOnlyList<string> Arguments, IReadOnlyDictionary<string, string> Environment);

public sealed record HistoryTurn(string User, string Assistant);

/// <summary>Everything a driver needs to start or resume a session.</summary>
public sealed record ChatSetup(LocalAgent Agent, string Executable, string WorkingDirectory)
{
    public string? Model { get; init; }
    public string? Effort { get; init; }
    public ChatAccess Access { get; init; } = ChatAccess.ReadOnly;
    public string? ResumeId { get; init; }
    public string Instructions { get; init; } = "";
    public IReadOnlyList<McpServerSpec> McpServers { get; init; } = [];
    public IReadOnlyList<HistoryTurn> History { get; init; } = [];
    public IReadOnlyList<string> ExtraArguments { get; init; } = [];
    public bool ViaAdapter { get; init; }
    /// <summary>Started only to read what the agent offers (models, levels): no session where it can be avoided.</summary>
    public bool Probing { get; init; }
}

/// <summary>A JSON helper for the drivers: a node's member, or null.</summary>
public static class Node
{
    public static JsonNode? At(this JsonNode? node, string key) => node is JsonObject o && o.TryGetPropertyValue(key, out var v) ? v : null;
    public static JsonArray Items(this JsonNode? node) => node as JsonArray ?? [];
    public static JsonNode Of(object? value) => value switch
    {
        null => null!,
        JsonNode n => n,
        string s => JsonValue.Create(s),
        bool b => JsonValue.Create(b),
        int i => JsonValue.Create(i),
        double d => JsonValue.Create(d),
        _ => JsonValue.Create(value.ToString()!),
    };
}
