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
