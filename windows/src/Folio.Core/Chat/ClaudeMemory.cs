using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Folio.Core.Agent;

namespace Folio.Core.Chat;

// Port of macos/.../FolioChat/ClaudeMemory.swift.

/// <summary>Claude Code keeps what it learns about the user (its auto memory) by working folder, and each chat has its own:
/// what one chat learned, the next did not know (issue 41). In Folio all agents share one memory instead (AgentMemory), so
/// Claude Code's own is turned off for Folio's chats, and what it kept in earlier ones is brought into the shared one. Claude
/// Code is told with a settings file on the command line: the user's own settings and projects stay as they are.</summary>
public static class ClaudeMemory
{
    static readonly object Gate = new();
    static readonly UTF8Encoding Utf8 = new(false);

    /// <summary>Beside the chats' folders (those are named by UUID).</summary>
    public static string SettingsFile(string chats) => Path.Combine(chats, "claude-settings.json");

    /// <summary>Claude Code's own folder.</summary>
    static string ConfigFolder => Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR") is { Length: > 0 } path
        ? path : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".claude");

    /// <summary>The options for a chat whose folder is <paramref name="chat"/>, once Prepare has written the file; none for
    /// another folder.</summary>
    public static List<string> Arguments(string chat)
    {
        if (Path.GetDirectoryName(Path.TrimEndingDirectorySeparator(chat)) is not { } chats) return [];
        var file = SettingsFile(chats);
        return File.Exists(file) ? ["--settings", file] : [];
    }

    /// <summary>Brings what earlier chats kept in folders of their own into the shared memory (copied; nothing of Claude Code's
    /// is changed), and writes the settings file. A user who has chosen a memory folder in Claude Code keeps it.</summary>
    public static void Prepare(string chats, AgentMemory? memory, string? config = null)
    {
        config ??= ConfigFolder;
        lock (Gate)
        {
            try
            {
                var settings = SettingsFile(chats);
                if (memory == null || ChosenFolder(config) is { Length: > 0 }) { if (File.Exists(settings)) File.Delete(settings); return; }
                Directory.CreateDirectory(chats);
                Gather(chats, config, memory);
                var wanted = Json.Encode(new JsonObject { ["autoMemoryEnabled"] = false });
                if (Read(settings) != wanted) File.WriteAllText(settings, wanted, Utf8);
            }
            // Not brought in: Claude Code goes on with its own, and the next start tries again.
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }

    static string? ChosenFolder(string config)
    {
        try { return (JsonNode.Parse(Read(Path.Combine(config, "settings.json")) ?? "null") as JsonObject).At("autoMemoryDirectory").Str(); }
        catch (JsonException) { return null; }
    }

    static string? Read(string file)
    {
        try { return File.Exists(file) ? File.ReadAllText(file) : null; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    /// <summary>Claude Code's name for a project's folder under "projects".</summary>
    public static string ProjectName(string folder) => string.Concat(folder.Select(c => char.IsAsciiLetterOrDigit(c) ? c : '-'));

    /// <summary>Takes each chat's own memory in, once: an entry for each of its notes, and the lines of its index that are not
    /// about a note.</summary>
    static void Gather(string chats, string config, AgentMemory memory)
    {
        var record = Path.Combine(memory.Folder, ".claude-chats.json");
        HashSet<string> done;
        try { done = JsonSerializer.Deserialize<HashSet<string>>(Read(record) ?? "[]") ?? []; }
        catch (JsonException) { done = []; }
        var before = done.Count;
        var entries = new List<string>();
        foreach (var place in Directory.GetDirectories(chats).Order(StringComparer.Ordinal))
        {
            var chat = Path.GetFileName(place);
            if (!Guid.TryParse(chat, out _) || done.Contains(chat)) continue;
            var source = Path.Combine(config, "projects", ProjectName(Path.GetFullPath(place)), "memory");
            if (!Directory.Exists(source)) continue;
            var names = Directory.GetFiles(source, "*.md").Select(f => Path.GetFileName(f)).Where(n => n != "MEMORY.md").Order(StringComparer.Ordinal).ToList();
            entries.AddRange(names.Select(n => Entry(Read(Path.Combine(source, n)) ?? "")).OfType<string>());
            foreach (var line in (Read(Path.Combine(source, "MEMORY.md")) ?? "").Split('\n').Select(l => l.Trim()))
                if (line.Length > 0 && line[0] != '#' && !names.Any(n => line.Contains($"({n})"))) entries.Add(AgentMemory.AsEntry(line));
            done.Add(chat);
        }
        if (done.Count == before) return;
        memory.Add(entries, MemoryDocument.Memory);
        File.WriteAllText(record, JsonSerializer.Serialize(done.Order(StringComparer.Ordinal)), Utf8);
    }

    /// <summary>A note's words as one entry of the shared memory, without the fields at its start.</summary>
    static string? Entry(string note)
    {
        var lines = note.Split('\n').Select(l => l.Trim()).ToList();
        if (lines[0] == "---" && lines.IndexOf("---", 1) is > 0 and var end) lines.RemoveRange(0, end + 1);
        lines.RemoveAll(l => l.Length == 0);
        return lines.Count == 0 ? null : string.Join('\n', lines.Select((l, i) => i == 0 ? "- " + l.TrimStart('#', '-', '*', ' ') : "  " + l));
    }
}
