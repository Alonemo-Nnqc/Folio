using System.Text.Json.Nodes;
using Folio.Core.Agent;
using Folio.Core.Chat;
using Folio.Core.Translate.Services;

namespace Folio.Core.Tests;

/// <summary>What Claude Code keeps of Folio's chats: one memory for all of them, and sessions under the chats' names (issue 41).
/// The same cases as macOS (ClaudeSessionTests.swift).</summary>
public sealed class ClaudeSessionTests : IDisposable
{
    const string A = "11111111-0000-4000-8000-000000000001", B = "22222222-0000-4000-8000-000000000002";
    readonly string _root = Path.Combine(Path.GetTempPath(), "folio claude " + Guid.NewGuid().ToString("N"));
    string Chats => Path.Combine(_root, "Chats");
    string Config => Path.Combine(_root, "config");
    AgentMemory Memory => new(Path.Combine(_root, "Memory"));

    public void Dispose() { try { Directory.Delete(_root, true); } catch (DirectoryNotFoundException) { } }

    static void Write(string path, string text)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
    }

    (string Folder, Func<string, string> Memory) Chat(string id)
    {
        var folder = Directory.CreateDirectory(Path.Combine(Chats, id)).FullName;
        return (folder, name => Path.Combine(Config, "projects", ClaudeMemory.ProjectName(folder), "memory", name));
    }

    [Fact]
    public void ChatsShareOneMemory()
    {
        var (a, _) = Chat(A);
        Assert.Empty(ClaudeMemory.Arguments(a));
        ClaudeMemory.Prepare(Chats, Memory, Config);
        var file = ClaudeMemory.SettingsFile(Chats);
        Assert.False(JsonNode.Parse(File.ReadAllText(file))!["autoMemoryEnabled"]!.GetValue<bool>());
        var entry = ChatCatalog.Entry(LocalAgent.Claude);
        Assert.Equal(["--settings", file], entry.LaunchArguments(new ChatSetup(LocalAgent.Claude, "claude", a)).TakeLast(2));
        Assert.Equal(["claude", "--resume", "s", "--settings", file], entry.ContinueCommand("s", a)!);
        Assert.Empty(ClaudeMemory.Arguments(Path.Combine(_root, "elsewhere", "probe")));
        // A memory folder the user chose stays.
        Write(Path.Combine(Config, "settings.json"), """{"autoMemoryDirectory": "~/memories"}""");
        ClaudeMemory.Prepare(Chats, Memory, Config);
        Assert.Empty(ClaudeMemory.Arguments(a));
    }

    [Fact]
    public void MemoriesOfEarlierChatsAreBroughtTogetherOnce()
    {
        var a = Chat(A).Memory;
        var b = Chat(B).Memory;
        Memory.Update(MemoryDocument.Memory, "already there");
        Write(a("style.md"), "---\nname: style\ndescription: x\n---\n\nLikes tables.\n\n**Why:** they are short.\n");
        Write(a("MEMORY.md"), "- [Style](style.md) — tables\n- Reads in Chinese");
        Write(b("style.md"), "Likes figures");
        Write(b("MEMORY.md"), "# Memory\r\n- [Style](style.md) — figures\r\n- Reads in Chinese\r\n");
        ClaudeMemory.Prepare(Chats, Memory, Config);
        Assert.Equal("- already there\n- Likes tables.\n  **Why:** they are short.\n- Reads in Chinese\n- Likes figures\n", Memory.Text(MemoryDocument.Memory));
        // The originals stay, and what is taken out of the shared memory is not brought back.
        Assert.Equal("Likes figures", File.ReadAllText(b("style.md")));
        Memory.Update(MemoryDocument.Memory, "", "Likes figures");
        ClaudeMemory.Prepare(Chats, Memory, Config);
        Assert.DoesNotContain("figures", Memory.Text(MemoryDocument.Memory));
    }

    [Fact]
    public void ProjectsAreNamedAsClaudeCodeDoes() =>
        Assert.Equal("C--Users-a-b-AppData-Roaming-Folio-Chats-1A-2", ClaudeMemory.ProjectName(@"C:\Users\a b\AppData\Roaming\Folio\Chats\1A-2"));

    /// <summary>With a stand-in for `claude` (a shell script, so not on Windows itself).</summary>
    string StandIn(string log)
    {
        var script = Path.Combine(_root, "claude");
        Write(script, """
            #!/bin/sh
            while IFS= read -r line; do
              case "$line" in
                *rename_session*) printf '%s\n' "$line" >> "LOG";;
                *'"type":"user"'*) printf '%s\n' "$line" >> "LOG.messages";;
              esac
              case "$line" in
                *control_request*) id=$(printf '%s' "$line" | sed 's/.*"request_id":"\([^"]*\)".*/\1/')
                  printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":{}}}\n' "$id";;
                *'"type":"user"'*) echo '{"type":"system","subtype":"init","session_id":"session-1"}'
                  echo '{"type":"result","subtype":"success","is_error":false,"result":"ok","session_id":"session-1"}';;
              esac
            done

            """.Replace("LOG", log));
        if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(script, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        return script;
    }

    /// <summary>The shared rules and memory: in a new session's instructions, and said again once when they changed.</summary>
    [Fact]
    public async Task ASessionHearsOfChangesToTheMemory()
    {
        if (OperatingSystem.IsWindows()) return;
        string log = Path.Combine(_root, "log"), script = StandIn(log);
        using var library = new Library(Path.Combine(_root, "library"));
        var environment = new ChatEnvironment(Chats) { CustomPaths = new Dictionary<LocalAgent, string> { [LocalAgent.Claude] = script }, Memory = Memory };
        Memory.Update(MemoryDocument.Rules, "Answer briefly");
        var session = new ChatSession(library, environment, LocalAgent.Claude, null, null, []);
        await session.Send("One");
        var instructions = File.ReadAllText(Path.Combine(Chats, session.Conversation.Id, "CLAUDE.md"));
        Assert.Contains("- Answer briefly", instructions);
        Assert.Contains("update_memory", instructions);
        Memory.Update(MemoryDocument.Memory, "Works on segmentation");
        await session.Send("Two");
        await session.Send("Three");
        await session.Close();
        // Changed while its agent was not running: the session goes on and is told.
        Memory.Update(MemoryDocument.Memory, "detection", "segmentation");
        var again = new ChatSession(library, environment, session.Conversation);
        await again.Send("Four");
        await again.Send("Five");
        await again.Close();
        var sent = File.ReadAllLines(log + ".messages");
        Assert.Equal([false, true, false, true, false], sent.Select(m => m.Contains("shared memory changed")));
        Assert.Contains("Works on segmentation", sent[1]);
        Assert.Contains("Works on detection", sent[3]);
    }

    /// <summary>A stand-in that answers by what it is asked: "slow" half an answer until it is stopped, "fail" an error,
    /// "empty" nothing, anything else "Answer". The messages go to `log`.</summary>
    ChatEnvironment Answering(string log)
    {
        var script = Path.Combine(_root, "claude");
        Write(script, """
            #!/bin/sh
            say() { echo '{"type":"assistant","message":{"id":"m","role":"assistant","model":"claude-x","usage":{"input_tokens":10,"cache_read_input_tokens":49000,"output_tokens":990},"content":[{"type":"text","text":"'"$1"'"}]},"session_id":"s"}'; }
            end() { echo '{"type":"result","subtype":"success","is_error":'"$1"',"result":"'"$2"'","modelUsage":{"claude-x[1m]":{"contextWindow":200000}},"session_id":"s"}'; }
            while IFS= read -r line; do
              case "$line" in
                *control_request*) id=$(printf '%s' "$line" | sed 's/.*"request_id":"\([^"]*\)".*/\1/')
                  printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":{}}}\n' "$id"
                  case "$line" in *interrupt*) end true interrupted;; esac;;
                *'"type":"user"'*) printf '%s\n' "$line" >> "LOG"
                  echo '{"type":"system","subtype":"init","session_id":"s"}'
                  case "$line" in
                    *slow*) say "Half an answer";;
                    *fail*) end true overloaded;;
                    *empty*) end false "";;
                    *) say Answer; end false Answer;;
                  esac;;
              esac
            done

            """.Replace("LOG", log));
        if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(script, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        return new ChatEnvironment(Chats) { CustomPaths = new Dictionary<LocalAgent, string> { [LocalAgent.Claude] = script } };
    }

    static List<string> Words(ChatSession session) => session.Messages.Select(m => m.PlainText).ToList();

    static async Task Until(Func<bool> done)
    {
        for (int i = 0; i < 500 && !done(); i++) await Task.Delay(20);
        Assert.True(done());
    }

    /// <summary>Asked while an answer is being written: sent one after the other when it ends; after a stop they wait.</summary>
    [Fact]
    public async Task MessagesWaitForTheAnswer()
    {
        if (OperatingSystem.IsWindows()) return;
        using var library = new Library(Path.Combine(_root, "library"));
        var session = new ChatSession(library, Answering(Path.Combine(_root, "log")), LocalAgent.Claude, null, null, []);
        var first = session.Send("slow one");
        await Until(() => session.Messages.Count == 2 && session.Messages[1].HasWords);
        await session.Send("two");
        await session.Send("three");
        await session.Run(ReadingSkills.All.First(k => k.Action != null));
        Assert.Equal(["two", "three"], session.Queue.Take(2).Select(r => r.Text));
        Assert.Equal((3, 2), (session.Queue.Count, session.Messages.Count));
        Assert.NotNull(session.Queue[2].Display);
        session.Unqueue(session.Queue[2].Id);
        // Stopped: they wait for the user.
        await session.Cancel();
        await first;
        Assert.Equal(["two", "three"], session.Queue.Select(r => r.Text));
        Assert.Equal(["slow one", "Half an answer"], Words(session));
        // Another message goes first; then those that waited, in order.
        await session.Send("four");
        Assert.Empty(session.Queue);
        Assert.Equal(["slow one", "Half an answer", "four", "Answer", "two", "Answer", "three", "Answer"], Words(session));
        // One that waits goes at once: the answer being written is stopped for it, and the rest follow.
        var again = session.Send("slow again");
        await Until(() => session.Messages[^1].PlainText == "Half an answer");
        await session.Send("five");
        await session.Send("six");
        await session.SendNow(session.Queue[1].Id);
        await again;
        Assert.Equal(["slow again", "Half an answer", "six", "Answer", "five", "Answer"], Words(session).TakeLast(6));
        Assert.IsType<ChatBlock.Stopped>(session.Messages[^5].Blocks[^1]);
        Assert.Equal((50000, 200000), session.ContextUsage);
        await session.Close();
    }

    /// <summary>What went wrong is kept by its name: each kind has its own.</summary>
    [Fact]
    public void EveryKindOfFailureHasItsName()
    {
        foreach (var kind in Enum.GetValues<FailureKind>()) Assert.Equal(kind, ChatFailure.KindOf(ChatFailure.Name(kind)));
    }

    /// <summary>Asked again: the question is not repeated, and the new answer takes the place of one that had no words.</summary>
    [Fact]
    public async Task TheLastQuestionIsAskedAgain()
    {
        if (OperatingSystem.IsWindows()) return;
        var log = Path.Combine(_root, "log");
        using var library = new Library(Path.Combine(_root, "library"));
        var environment = Answering(log);
        var session = new ChatSession(library, environment, LocalAgent.Claude, null, null, []);
        await session.Send("one");
        await session.Send("empty", [new ChatContextItem("selection", "Quoted", "P", 3)]);
        Assert.Equal(4, session.Messages.Count);
        Assert.Equal(FailureKind.Empty, Assert.IsType<ChatBlock.Error>(session.Messages[3].Blocks[^1]).Kind);
        var id = session.Messages[3].Id;
        await session.Retry();
        Assert.Equal((4, id, 1), (session.Messages.Count, session.Messages[3].Id, session.Messages[3].Blocks.Count));
        await session.Send("fail");
        await session.Retry();
        Assert.Equal((6, 1), (session.Messages.Count, session.Messages[5].Blocks.Count));
        var asked = File.ReadAllLines(log).Length;
        await session.Close();
        // From the record, a quick action goes with its instruction, as it did.
        var skill = ReadingSkills.All.First(k => k.Action != null);
        await session.Run(skill);
        await session.Close();
        var reopened = new ChatSession(library, environment, session.Conversation);
        Assert.Equal(8, reopened.Messages.Count);
        await reopened.Retry();
        // (That answer had words: it stays, and another follows.)
        Assert.Equal(9, reopened.Messages.Count);
        Assert.Equal(asked + 2, File.ReadAllLines(log).Length);
        Assert.All(File.ReadAllLines(log).TakeLast(2), line => Assert.Contains($"Use the {skill.Id} skill", line));
        var kept = new ChatSession(library, environment, session.Conversation);
        Assert.Equal(reopened.Messages.Select(m => m.StoredContent), kept.Messages.Select(m => m.StoredContent));
        await reopened.Close();
    }

    [Fact]
    public async Task SessionsHaveTheChatsName()
    {
        if (OperatingSystem.IsWindows()) return;
        string log = Path.Combine(_root, "log"), script = StandIn(log);
        List<string> Names() => File.Exists(log) ? File.ReadAllLines(log).Select(l => JsonNode.Parse(l)!["request"]!["title"]!.GetValue<string>()).ToList() : [];
        async Task<List<string>> Wait(int count)
        {
            for (int i = 0; i < 100 && Names().Count < count; i++) await Task.Delay(50);
            await Task.Delay(200);
            return Names();
        }
        using var library = new Library(Path.Combine(_root, "library"));
        var environment = new ChatEnvironment(Chats) { CustomPaths = new Dictionary<LocalAgent, string> { [LocalAgent.Claude] = script } };
        var session = new ChatSession(library, environment, LocalAgent.Claude, null, null, []);
        await session.Connect();
        Assert.Empty(Names());
        await session.Send("What is attention?");
        Assert.Equal(["What is attention?"], await Wait(1));
        session.Rename("Attention");
        Assert.Equal(["What is attention?", "Attention"], await Wait(2));
        await session.Send("And then?");
        await session.Close();
        var again = new ChatSession(library, environment, session.Conversation);
        await again.Connect();
        Assert.Equal(2, (await Wait(3)).Count);
        await again.Close();
        again.Rename("Transformers");
        await again.Connect();
        Assert.Equal("Transformers", (await Wait(3)).Last());
        await again.Close();
    }
}
