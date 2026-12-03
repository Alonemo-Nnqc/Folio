namespace Folio.Core.Chat;

/// <summary>Port of macos/.../FolioChat/ChatSkillLibrary.swift (CHAT-19): the user's own skills for the reading chat —
/// folders in the open Agent Skills format (a SKILL.md with `name` and `description`) — imported into a folder of
/// Folio's own. Each chat gets a copy of the ones that are on.</summary>
public static class ChatSkillLibrary
{
    public sealed record OwnSkill(string Id, string Name, string Description, string Folder);

    public sealed class NoSkillException() : Exception("No skill here: a skill is a folder with a SKILL.md");

    /// <summary>`name` and `description` from a skill's SKILL.md front matter (the folder's name when it has none).</summary>
    public static (string Name, string Description)? Describe(string folder)
    {
        var file = Path.Combine(folder, "SKILL.md");
        if (!File.Exists(file)) return null;
        var lines = File.ReadAllLines(file);
        string name = Path.GetFileName(folder), description = "";
        if (lines.Length > 0 && lines[0].Trim() == "---")
        {
            foreach (var line in lines.Skip(1))
            {
                if (line.Trim() == "---") break;
                var colon = line.IndexOf(':');
                if (colon < 0) continue;
                var key = line[..colon].Trim();
                var value = line[(colon + 1)..].Trim();
                if (value.Length >= 2 && (value[0] == '"' || value[0] == '\'') && value[^1] == value[0]) value = value[1..^1];
                if (key == "name" && value.Length > 0) name = value;
                if (key == "description") description = value;
            }
        }
        if (description.Length == 0)
            description = lines.Select(l => l.Trim()).FirstOrDefault(l => l.Length > 0 && !l.StartsWith('#') && l != "---") ?? "";
        return (name, description);
    }

    public static List<OwnSkill> List(string root) => !Directory.Exists(root) ? []
        : Directory.GetDirectories(root).Where(d => !Path.GetFileName(d).StartsWith('.'))
            .Select(d => Describe(d) is { } x ? new OwnSkill(Path.GetFileName(d), x.Name, x.Description, d) : null)
            .OfType<OwnSkill>().OrderBy(s => s.Name, StringComparer.CurrentCultureIgnoreCase).ToList();

    /// <summary>Imports what `source` holds: one skill (a folder with SKILL.md, or the SKILL.md itself) or a folder of
    /// skills. A skill with the name of one already there replaces it; one named like Folio's own gets "my-" in front.</summary>
    public static List<OwnSkill> Import(string source, string root)
    {
        List<string> folders;
        if (Path.GetFileName(source).Equals("SKILL.md", StringComparison.OrdinalIgnoreCase)) folders = [Path.GetDirectoryName(source)!];
        else if (File.Exists(Path.Combine(source, "SKILL.md"))) folders = [source];
        else folders = Directory.Exists(source) ? Directory.GetDirectories(source).Where(d => File.Exists(Path.Combine(d, "SKILL.md"))).ToList() : [];
        if (folders.Count == 0) throw new NoSkillException();
        Directory.CreateDirectory(root);
        var builtIn = ReadingSkills.All.Select(k => k.Id).ToHashSet();
        var imported = new List<OwnSkill>();
        foreach (var folder in folders)
        {
            var name = SafeName(Describe(folder)?.Name ?? Path.GetFileName(folder));
            if (builtIn.Contains(name)) name = "my-" + name;
            var target = Path.Combine(root, name);
            if (Path.GetFullPath(target).TrimEnd('\\', '/') == Path.GetFullPath(folder).TrimEnd('\\', '/')) continue;
            if (Directory.Exists(target)) Directory.Delete(target, true);
            ChatWorkspace.CopyFolder(folder, target);
            if (Describe(target) is { } x) imported.Add(new OwnSkill(name, x.Name, x.Description, target));
        }
        return imported;
    }

    public static void Remove(OwnSkill skill) => Directory.Delete(skill.Folder, true);

    /// <summary>A folder name agents accept: lowercase letters, digits and hyphens.</summary>
    internal static string SafeName(string name)
    {
        var lowered = new string(name.ToLowerInvariant().Select(c => c < 128 && char.IsLetterOrDigit(c) ? c : '-').ToArray());
        var joined = string.Join('-', lowered.Split('-', StringSplitOptions.RemoveEmptyEntries));
        if (joined.Length == 0)
        {
            uint hash = 5381;
            foreach (var r in name.EnumerateRunes()) hash = unchecked(hash * 33 + (uint)r.Value);
            return "skill-" + ToBase36(hash);
        }
        return joined.Length > 64 ? joined[..64] : joined;
    }

    static string ToBase36(uint value)
    {
        const string digits = "0123456789abcdefghijklmnopqrstuvwxyz";
        var text = "";
        do { text = digits[(int)(value % 36)] + text; value /= 36; } while (value > 0);
        return text;
    }
}
