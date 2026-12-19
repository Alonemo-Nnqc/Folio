using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Folio.Core.Chat;

/// <summary>Port of macos/.../FolioChat/ChatSkillLibrary.swift and SkillPack.swift (CHAT-19): the user's own skills for
/// the reading chat — folders in the open Agent Skills format (a SKILL.md with `name` and `description`) — imported into
/// a folder of Folio's own. Each chat gets a copy of the ones that are on. What was added together (a repository, a
/// folder of skills) stays together as a pack, recorded in `.packs.json`.</summary>
public static partial class ChatSkillLibrary
{
    public sealed record OwnSkill(string Id, string Name, string Description, string Folder);

    public sealed class NoSkillException() : Exception("No skill here: a skill is a folder with a SKILL.md");

    /// <summary>`name` and `description` from a skill's SKILL.md front matter (the folder's name when it has none).</summary>
    public static (string Name, string Description)? Describe(string folder)
    {
        var file = Path.Combine(folder, "SKILL.md");
        if (!File.Exists(file)) return null;
        var lines = File.ReadAllText(file).Replace("\r\n", "\n").Split('\n');
        var fields = FrontMatter(lines);
        var name = fields.TryGetValue("name", out var n) && n.Length > 0 ? n : Path.GetFileName(folder.TrimEnd('\\', '/'));
        var description = fields.GetValueOrDefault("description") ?? "";
        // No front matter: the first line of text that is not a heading.
        if (description.Length == 0)
            description = lines.Select(l => l.Trim()).FirstOrDefault(l => l.Length > 0 && !l.StartsWith('#') && l != "---") ?? "";
        return (name, description);
    }

    /// <summary>The fields at the top of a SKILL.md. A value may run over several lines, as YAML allows ("description: >").</summary>
    static Dictionary<string, string> FrontMatter(string[] lines)
    {
        var fields = new Dictionary<string, string>();
        if (lines.Length == 0 || lines[0].Trim() != "---") return fields;
        string? key = null;
        foreach (var line in lines.Skip(1))
        {
            var trimmed = line.Trim();
            if (trimmed == "---") break;
            if ((line.Length > 0 && char.IsWhiteSpace(line[0])) || !line.Contains(':'))
            {
                if (key != null && trimmed.Length > 0) fields[key] = string.Join(' ', new[] { fields.GetValueOrDefault(key) ?? "", trimmed }.Where(x => x.Length > 0));
                continue;
            }
            var colon = line.IndexOf(':');
            key = line[..colon].Trim();
            var value = line[(colon + 1)..].Trim();
            fields[key] = BlockMark().IsMatch(value) ? "" : value;
        }
        foreach (var (k, value) in fields.ToList())
            if (value.Length >= 2 && (value[0] == '"' || value[0] == '\'') && value[^1] == value[0]) fields[k] = value[1..^1];
        return fields;
    }

    [GeneratedRegex(@"^[>|][+-]?\d?$")]
    private static partial Regex BlockMark();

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
        return Install(folders, null, null, root);
    }

    /// <summary>The folder name a skill gets in Folio.</summary>
    internal static string Id(string folder, string? fallback = null)
    {
        var own = Path.GetFileName(folder.TrimEnd('\\', '/'));
        var described = Describe(folder)?.Name ?? own;
        var name = SafeName(described == own ? fallback ?? described : described);
        return ReadingSkills.All.Any(k => k.Id == name) ? "my-" + name : name;
    }

    /// <summary>Copies skills into `root`. Links in them become what they point to, when that is inside `boundary` (null:
    /// anywhere); the others are left out, so that a skill from the web cannot bring in the user's own files.</summary>
    internal static List<OwnSkill> Install(IReadOnlyList<string> folders, IReadOnlyList<string>? names, string? boundary, string root)
    {
        Directory.CreateDirectory(root);
        var imported = new List<OwnSkill>();
        for (var index = 0; index < folders.Count; index++)
        {
            var folder = Real(folders[index]);
            var id = Id(folder, names?[index]);
            var target = Path.Combine(root, id);
            if (Same(Real(target), folder)) continue;
            // Whole before it takes the place of the one there.
            var draft = Path.Combine(root, ".new-" + Guid.NewGuid().ToString("N"));
            try
            {
                Copy(folder, draft, folder, boundary == null ? null : Real(boundary), top: true);
                if (Directory.Exists(target))
                {
                    var old = Path.Combine(root, ".old-" + Guid.NewGuid().ToString("N"));
                    Directory.Move(target, old);
                    Directory.Move(draft, target);
                    try { Directory.Delete(old, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
                }
                else Directory.Move(draft, target);
            }
            finally { if (Directory.Exists(draft)) try { Directory.Delete(draft, true); } catch (IOException) { } }
            if (Describe(target) is { } x) imported.Add(new OwnSkill(id, x.Name, x.Description, target));
        }
        return imported;
    }

    static bool IsLink(FileSystemInfo info) => info.Attributes.HasFlag(FileAttributes.ReparsePoint) || info.LinkTarget != null;

    /// <summary>A path with the links on the way to it followed.</summary>
    static string Real(string path)
    {
        var full = Path.GetFullPath(path).TrimEnd('\\', '/');
        try
        {
            FileSystemInfo info = Directory.Exists(full) ? new DirectoryInfo(full) : new FileInfo(full);
            if (info.LinkTarget != null && info.ResolveLinkTarget(true) is { } resolved) return resolved.FullName.TrimEnd('\\', '/');
        }
        catch (IOException) { }
        return full;
    }

    static bool Same(string a, string b) => string.Equals(a.TrimEnd('\\', '/'), b.TrimEnd('\\', '/'), OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal);

    static bool Inside(string path, string folder) =>
        (path.TrimEnd('\\', '/') + Path.DirectorySeparatorChar).StartsWith(folder.TrimEnd('\\', '/') + Path.DirectorySeparatorChar,
            OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal);

    /// <summary>`source` into `target`; a link is copied as what it leads to (`followed`: no further links in that).</summary>
    static void Copy(string source, string target, string skill, string? boundary, bool top = false, bool followed = false)
    {
        Directory.CreateDirectory(target);
        foreach (var entry in new DirectoryInfo(source).EnumerateFileSystemInfos())
        {
            if (top && entry.Name is ".git" or ".DS_Store") continue;
            var place = Path.Combine(target, entry.Name);
            if (IsLink(entry))
            {
                if (followed) continue;
                FileSystemInfo? real;
                try { real = entry.ResolveLinkTarget(true); } catch (IOException) { real = null; }
                if (real == null || !real.Exists) continue;
                var path = real.FullName;
                // Not one that leads to a folder it is in itself, nor out of the repository.
                if (Inside(skill, path) || (boundary != null && !Inside(path, boundary))) continue;
                if (real is DirectoryInfo) Copy(path, place, skill, boundary, followed: true);
                else File.Copy(path, place, true);
            }
            else if (entry is DirectoryInfo) Copy(entry.FullName, place, skill, boundary, followed: followed);
            else File.Copy(entry.FullName, place, true);
        }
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

    // Packs

    /// <summary>Skills that were added together. `Link`: the repository's address as it was given; null for a folder.</summary>
    public sealed record SkillPack(string Id, string Title, string? Link, DateTime Added, List<string> Skills);

    static string Record(string root) => Path.Combine(root, ".packs.json");
    static readonly DateTime Reference = new(2001, 1, 1, 0, 0, 0, DateTimeKind.Utc);

    /// <summary>As the Mac keeps it (a date in seconds since 2001), so the folder means the same on both.</summary>
    static List<SkillPack> Recorded(string root)
    {
        try
        {
            if (JsonNode.Parse(File.ReadAllText(Record(root))) is not JsonArray array) return [];
            return array.OfType<JsonObject>().Select(o => new SkillPack(
                (string?)o["id"] ?? Guid.NewGuid().ToString(), (string?)o["title"] ?? "", (string?)o["link"],
                Reference.AddSeconds((double?)o["added"] ?? 0), o["skills"] is JsonArray s ? s.Select(x => (string?)x).OfType<string>().ToList() : [])).ToList();
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException or InvalidOperationException or FormatException) { return []; }
    }

    static void Write(List<SkillPack> packs, string root)
    {
        var array = new JsonArray([.. packs.Select(p =>
        {
            var o = new JsonObject { ["added"] = (p.Added - Reference).TotalSeconds, ["id"] = p.Id };
            if (p.Link != null) o["link"] = p.Link;
            o["skills"] = new JsonArray([.. p.Skills.Select(x => (JsonNode)x)]);
            o["title"] = p.Title;
            return (JsonNode)o;
        })]);
        Directory.CreateDirectory(root);
        var temp = Record(root) + ".tmp";
        File.WriteAllText(temp, array.ToJsonString(new JsonSerializerOptions { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping }));
        File.Move(temp, Record(root), true);
    }

    /// <summary>The packs in the order they were added, each with its skills. A skill no pack has (added before there were
    /// packs, or put into the folder by hand) is one of its own.</summary>
    public static List<(SkillPack Pack, List<OwnSkill> Skills)> Packs(string root)
    {
        var skills = List(root);
        var left = skills.ToDictionary(s => s.Id);
        var packs = new List<(SkillPack, List<OwnSkill>)>();
        foreach (var pack in Recorded(root))
        {
            var own = pack.Skills.Select(id => left.Remove(id, out var s) ? s : null).OfType<OwnSkill>()
                .OrderBy(s => s.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
            if (own.Count > 0) packs.Add((pack, own));
        }
        foreach (var skill in skills.Where(s => left.ContainsKey(s.Id)))
            packs.Add((new SkillPack("skill:" + skill.Id, skill.Name, null, DateTime.MinValue, [skill.Id]), [skill]));
        return packs;
    }

    /// <summary>Adds a folder the user chose: a skill, or a folder of skills.</summary>
    public static SkillPack AddFolder(string folder, string root)
    {
        var skills = Import(folder, root);
        if (skills.Count == 0) throw new NoSkillException();
        return Remember(new SkillPack(Guid.NewGuid().ToString().ToUpperInvariant(), skills.Count == 1 ? skills[0].Name : Path.GetFileName(folder.TrimEnd('\\', '/')),
            null, DateTime.UtcNow, [.. skills.Select(s => s.Id)]), root);
    }

    /// <summary>Adds skills found in a repository. Those of the same repository join the pack it already has.</summary>
    public static SkillPack AddFound(IReadOnlyList<SkillRepository.Found> found, SkillRepository.Checkout checkout, string root)
    {
        var skills = Install([.. found.Select(f => f.Folder)], null, checkout.Folder, root);
        if (skills.Count == 0) throw new NoSkillException();
        var link = checkout.Link;
        var same = Recorded(root).FirstOrDefault(p => p.Link != null && SkillRepository.Link.TryParse(p.Link)?.Repository == link.Repository);
        if (same != null)
            // Its skills may come from different folders of the repository from now on.
            return Remember(same with { Skills = [.. same.Skills.Union(skills.Select(s => s.Id)).Order(StringComparer.Ordinal)], Link = same.Link == link.Address ? same.Link : link.Home }, root);
        return Remember(new SkillPack(Guid.NewGuid().ToString().ToUpperInvariant(), link.Title, link.Address, DateTime.UtcNow, [.. skills.Select(s => s.Id)]), root);
    }

    /// <summary>Gets a repository's skills again. Returns the names of those that changed.</summary>
    public static List<string> Update(SkillPack pack, SkillRepository.Checkout checkout, string root)
    {
        var own = List(root).Where(s => pack.Skills.Contains(s.Id)).ToList();
        var changed = new List<string>();
        foreach (var found in checkout.Skills)
        {
            if (own.FirstOrDefault(s => s.Id == found.Id) is not { } skill) continue;
            var before = Contents(skill.Folder);
            Install([found.Folder], null, checkout.Folder, root);
            if (!Contents(skill.Folder).SequenceEqual(before)) changed.Add(found.Name);
        }
        return changed;
    }

    static SortedDictionary<string, string> Contents(string folder)
    {
        var all = new SortedDictionary<string, string>(StringComparer.Ordinal);
        if (!Directory.Exists(folder)) return all;
        foreach (var file in Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories))
            all[Path.GetRelativePath(folder, file)] = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(file)));
        return all;
    }

    public static void RemovePack(SkillPack pack, string root)
    {
        foreach (var skill in List(root).Where(s => pack.Skills.Contains(s.Id))) Remove(skill);
        Write([.. Recorded(root).Where(p => p.Id != pack.Id)], root);
    }

    /// <summary>Records the pack; a skill it took over from another is no longer the other's.</summary>
    static SkillPack Remember(SkillPack pack, string root)
    {
        var packs = Recorded(root).Select(p => p.Id == pack.Id ? p : p with { Skills = [.. p.Skills.Where(s => !pack.Skills.Contains(s))] }).ToList();
        var index = packs.FindIndex(p => p.Id == pack.Id);
        if (index >= 0) packs[index] = pack; else packs.Add(pack);
        Write([.. packs.Where(p => p.Skills.Count > 0)], root);
        return pack;
    }
}
