using System.Diagnostics;
using System.IO.Compression;
using System.Net;
using System.Text.RegularExpressions;

namespace Folio.Core.Chat;

/// <summary>Port of macos/.../FolioChat/SkillRepository.swift: skills from a repository on the web (设置 ▸ 智能体 ▸ 技能 ▸
/// 添加). The address is understood as people copy it, the repository fetched into a temporary folder, and the skills in it
/// found for the user to choose from.</summary>
public static partial class SkillRepository
{
    public enum FailureKind { NotALink, NotFound, NoSkill, Network, TooLarge }

    public sealed class Failure(FailureKind kind, string detail = "") : Exception(Describe(kind, detail))
    {
        public FailureKind Kind { get; } = kind;

        static string Describe(FailureKind kind, string detail) => kind switch
        {
            FailureKind.NotALink => Loc.S("这不是仓库链接"),
            FailureKind.NotFound => Loc.S("找不到这个仓库，或者它不是公开的"),
            FailureKind.NoSkill => Loc.S("这个仓库里没有技能（含有 SKILL.md 的文件夹）"),
            FailureKind.Network => Loc.S("无法下载：%@", detail),
            _ => Loc.S("仓库太大，请改用其中某个技能文件夹的链接，或下载后从文件夹添加"),
        };
    }

    /// <summary>A repository's address, and the part of it that was meant.</summary>
    public sealed partial class Link
    {
        public string Host { get; private set; } = "";
        /// <summary>"owner/name"; with groups on GitLab, all of them.</summary>
        public string Name { get; private set; } = "";
        /// <summary>What follows /tree/ or /blob/: the branch and a path, not yet told apart (a branch may have slashes).</summary>
        public List<string> Tail { get; private set; } = [];
        /// <summary>One skill by name (skills.sh/owner/repo/skill, `--skill name`).</summary>
        public string? Skill { get; private set; }
        internal bool OverSsh { get; private set; }

        public string Repository => (Host + "/" + Name).ToLowerInvariant();
        public string Home => $"https://{Host}/{Name}";
        public string Title => Name;
        public string Address
        {
            get
            {
                var place = Tail.Count == 0 ? Home : Home + (Host.Contains("gitlab") ? "/-/tree/" : "/tree/") + string.Join('/', Tail);
                return Skill is { } skill ? $"{place} --skill {skill}" : place;
            }
        }

        public static Link? TryParse(string text) { try { return new Link(text); } catch (Failure) { return null; } }

        public Link(string text)
        {
            var words = text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).ToList();
            // The command skill sites give: npx skills add owner/repo --skill name
            if (words.IndexOf("add") is var add and > 0) words.RemoveRange(0, add + 1);
            if (words.FindIndex(w => w is "--skill" or "-s") is var flag and >= 0 && flag + 1 < words.Count)
            {
                Skill = words[flag + 1];
                words.RemoveRange(flag, 2);
            }
            words.RemoveAll(w => w.StartsWith('-'));
            if (words.Count != 1) throw new Failure(FailureKind.NotALink);
            var address = words[0];
            if (SshAddress().Match(address) is { Success: true } ssh)
            {
                address = $"https://{ssh.Groups[1].Value}/{ssh.Groups[2].Value}";
                OverSsh = true;
            }
            // owner/repo alone is GitHub's.
            if (!address.Contains("://")) address = (address.Split('/')[0].Contains('.') ? "https://" : "https://github.com/") + address;
            if (!Uri.TryCreate(address, UriKind.Absolute, out var url) || url.Scheme is not ("https" or "http") || url.UserInfo.Length > 0)
                throw new Failure(FailureKind.NotALink);
            var host = url.Host.ToLowerInvariant();
            if (!host.Contains('.')) throw new Failure(FailureKind.NotALink);
            if (host.StartsWith("www.")) host = host[4..];
            var parts = url.AbsolutePath.Split('/', StringSplitOptions.RemoveEmptyEntries).Select(Uri.UnescapeDataString).ToList();
            if (parts.Count < 2 || parts.Any(p => p == ".." || (p.StartsWith('-') && p != "-"))) throw new Failure(FailureKind.NotALink);
            switch (host)
            {
                case "skills.sh":
                    host = "github.com";
                    if (parts.Count > 2) { Skill = parts[2]; parts = parts.Take(2).ToList(); }
                    break;
                case "raw.githubusercontent.com":
                    host = "github.com";
                    Tail = parts.Skip(2).ToList();
                    if (Tail.Count >= 2 && Tail[0] == "refs" && Tail[1] == "heads") Tail.RemoveRange(0, 2);
                    parts = parts.Take(2).ToList();
                    break;
                default:
                    if (parts.FindIndex(p => p is "tree" or "blob" or "src") is var mark and >= 2)
                    {
                        Tail = parts.Skip(mark + 1).ToList();
                        if (parts[mark] == "src" && Tail.FirstOrDefault() == "branch") Tail.RemoveAt(0);
                        parts = parts.Take(mark).ToList();
                    }
                    if (parts.LastOrDefault() == "-") parts.RemoveAt(parts.Count - 1);
                    // A page of the repository (its issues, say), not a part of it.
                    if (!host.Contains("gitlab")) parts = parts.Take(2).ToList();
                    break;
            }
            if (Tail.Count > 0 && Tail[^1].Equals("skill.md", StringComparison.OrdinalIgnoreCase)) Tail.RemoveAt(Tail.Count - 1);
            if (parts[^1].EndsWith(".git")) parts[^1] = parts[^1][..^4];
            if (parts.Count < 2 || !parts.All(p => PlainPart().IsMatch(p))) throw new Failure(FailureKind.NotALink);
            Host = host;
            Name = string.Join('/', parts);
        }

        /// <summary>The branch and the path, as they may be told apart; the likeliest first. An empty branch is the default one.</summary>
        public List<(string Branch, string Path)> Places => Tail.Count == 0 ? [("", "")]
            : Enumerable.Range(1, Math.Min(3, Tail.Count)).Select(n => (string.Join('/', Tail.Take(n)), string.Join('/', Tail.Skip(n)))).ToList();

        [GeneratedRegex(@"^(?:ssh://)?git@([A-Za-z0-9.-]+)[:/](.+)$")]
        private static partial Regex SshAddress();
        [GeneratedRegex(@"^[A-Za-z0-9._-]+$")]
        private static partial Regex PlainPart();
    }

    /// <summary>`HasPrograms`: programs among its files, which an agent may run.</summary>
    public sealed record Found(string Id, string Name, string Description, string Folder, bool HasPrograms);

    /// <summary>A repository fetched into a folder of its own; `Discard` it when done.</summary>
    public sealed record Checkout(Link Link, string Folder, List<Found> Skills)
    {
        public void Discard() { try { if (Directory.Exists(Folder)) Directory.Delete(Folder, true); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } }
    }

    internal const long SizeLimit = 300_000_000;

    public static async Task<Checkout> Fetch(string address, CancellationToken cancel = default)
    {
        var link = new Link(address);
        var folder = Path.Combine(Path.GetTempPath(), "folio-skills-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(folder);
        try
        {
            foreach (var (branch, path) in link.Places)
            {
                try
                {
                    var root = await Download(link, branch, folder, cancel);
                    cancel.ThrowIfCancellationRequested();
                    var start = path.Length == 0 ? root : Path.Combine(root, path.Replace('/', Path.DirectorySeparatorChar));
                    if (!Directory.Exists(start)) continue;
                    var skills = Find(start);
                    if (link.Skill is { } skill) skills = skills.Where(s => s.Id == skill || s.Name == skill || Path.GetFileName(s.Folder) == skill).ToList();
                    if (skills.Count == 0) throw new Failure(FailureKind.NoSkill);
                    return new Checkout(link, folder, skills);
                }
                catch (Failure f) when (f.Kind == FailureKind.NotFound) { }
            }
            throw new Failure(FailureKind.NotFound);
        }
        catch
        {
            try { Directory.Delete(folder, true); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            throw;
        }
    }

    /// <summary>The folders with a SKILL.md, one of each name: many repositories hold copies for several agents (.claude/skills…).</summary>
    public static List<Found> Find(string start)
    {
        var found = new List<(Found Skill, bool Hidden, int Depth)>();
        void Visit(string folder, bool hidden, int depth)
        {
            if (File.Exists(Path.Combine(folder, "SKILL.md")) && ChatSkillLibrary.Describe(folder) is { } about)
            {
                found.Add((new Found(ChatSkillLibrary.Id(folder), about.Name, about.Description, folder, HasPrograms(folder)), hidden, depth));
                // A skill at the top of a repository may have others beside it; inside one there are none.
                if (depth > 0) return;
            }
            if (depth >= 8 || found.Count >= 500) return;
            foreach (var entry in new DirectoryInfo(folder).EnumerateDirectories())
            {
                if (entry.Attributes.HasFlag(FileAttributes.ReparsePoint) || entry.Name is ".git" or "node_modules") continue;
                Visit(entry.FullName, hidden || entry.Name.StartsWith('.'), depth + 1);
            }
        }
        Visit(start, false, 0);
        var seen = new HashSet<string>();
        return found.OrderBy(f => f.Hidden ? 1 : 0).ThenBy(f => f.Depth).ThenBy(f => f.Skill.Folder, StringComparer.Ordinal)
            .Select(f => f.Skill).Where(s => seen.Add(s.Id))
            .OrderBy(s => s.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
    }

    static readonly HashSet<string> ProgramKinds = ["sh", "bash", "zsh", "py", "js", "mjs", "cjs", "ts", "rb", "pl", "php", "swift", "go", "command", "applescript", "ps1", "bat", "cmd", "exe"];

    static bool HasPrograms(string folder) =>
        Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories).Any(f => ProgramKinds.Contains(Path.GetExtension(f).TrimStart('.').ToLowerInvariant()));

    // Fetching

    static readonly HttpClient Http = new(new SocketsHttpHandler { AllowAutoRedirect = true, AutomaticDecompression = DecompressionMethods.All }) { Timeout = TimeSpan.FromSeconds(60) };

    /// <summary>GitHub's and GitLab's archives need no git; other hosts, and repositories only the user can read, go through it.</summary>
    static async Task<string> Download(Link link, string branch, string folder, CancellationToken cancel)
    {
        var reference = branch.Length == 0 ? "HEAD" : string.Join('/', branch.Split('/').Select(Uri.EscapeDataString));
        var archive = link.OverSsh ? null : link.Host switch
        {
            "github.com" => $"{link.Home}/archive/{reference}.zip",
            "gitlab.com" => $"{link.Home}/-/archive/{reference}/archive.zip",
            _ => null,
        };
        if (archive != null)
        {
            try { return await Unpack(archive, folder, cancel); }
            catch (Failure f) when (f.Kind == FailureKind.NotFound && Git != null) { }
        }
        return await Clone(link, branch, folder, cancel);
    }

    static async Task<string> Unpack(string address, string folder, CancellationToken cancel)
    {
        var file = Path.Combine(folder, Guid.NewGuid().ToString("N") + ".zip");
        try
        {
            using (var request = new HttpRequestMessage(HttpMethod.Get, address))
            {
                request.Headers.UserAgent.ParseAdd("Folio");
                HttpResponseMessage response;
                try { response = await Http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancel); }
                catch (OperationCanceledException) when (cancel.IsCancellationRequested) { throw; }
                catch (Exception e) when (e is HttpRequestException or TaskCanceledException) { throw new Failure(FailureKind.Network, e.Message); }
                using (response)
                {
                    var status = (int)response.StatusCode;
                    if (status != 200) throw status is 401 or 403 or 404 ? new Failure(FailureKind.NotFound) : new Failure(FailureKind.Network, $"HTTP {status}");
                    if (response.Content.Headers.ContentLength > SizeLimit) throw new Failure(FailureKind.TooLarge);
                    await using var source = await response.Content.ReadAsStreamAsync(cancel);
                    await using var target = File.Create(file);
                    var buffer = new byte[81920];
                    long total = 0;
                    int read;
                    while ((read = await source.ReadAsync(buffer, cancel)) > 0)
                    {
                        total += read;
                        if (total > SizeLimit) throw new Failure(FailureKind.TooLarge);
                        await target.WriteAsync(buffer.AsMemory(0, read), cancel);
                    }
                }
            }
            // A page that asks to sign in is not an archive.
            using (var check = File.OpenRead(file))
                if (check.ReadByte() != 'P' || check.ReadByte() != 'K') throw new Failure(FailureKind.NotFound);
            var place = Path.Combine(folder, Guid.NewGuid().ToString("N"));
            try { ZipFile.ExtractToDirectory(file, place); }
            catch (Exception e) when (e is InvalidDataException or IOException) { throw new Failure(FailureKind.Network, e.Message); }
            // Everything is in one folder named after the repository and the branch.
            var entries = Directory.GetFileSystemEntries(place);
            return entries.Length == 1 && Directory.Exists(entries[0]) ? entries[0] : place;
        }
        finally { try { File.Delete(file); } catch (IOException) { } }
    }

    /// <summary>Git where it is installed.</summary>
    static readonly string? Git = FindGit();

    static string? FindGit()
    {
        var names = OperatingSystem.IsWindows() ? new[] { "git.exe" } : ["git"];
        var places = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries).ToList();
        if (OperatingSystem.IsWindows())
            places.AddRange([Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Git", "cmd"),
                             Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Git", "cmd")]);
        return places.SelectMany(p => names.Select(n => Path.Combine(p, n))).FirstOrDefault(File.Exists);
    }

    static async Task<string> Clone(Link link, string branch, string folder, CancellationToken cancel)
    {
        if (Git is not { } git) throw new Failure(FailureKind.NotFound);
        var target = Path.Combine(folder, Guid.NewGuid().ToString("N"));
        var address = link.OverSsh ? $"ssh://git@{link.Host}/{link.Name}.git" : $"{link.Home}.git";
        var info = new ProcessStartInfo(git) { RedirectStandardError = true, RedirectStandardOutput = true, RedirectStandardInput = true, UseShellExecute = false, CreateNoWindow = true };
        // Links as plain files; no hooks; never a question in a window nobody sees.
        foreach (var a in new[] { "-c", "core.symlinks=false", "-c", "core.hooksPath=" + (OperatingSystem.IsWindows() ? "NUL" : "/dev/null"), "clone", "--quiet", "--depth", "1", "--single-branch" }) info.ArgumentList.Add(a);
        if (branch.Length > 0) { info.ArgumentList.Add("--branch"); info.ArgumentList.Add(branch); }
        foreach (var a in new[] { "--", address, target }) info.ArgumentList.Add(a);
        info.Environment["GIT_TERMINAL_PROMPT"] = "0";
        info.Environment["GCM_INTERACTIVE"] = "never";
        info.Environment["GIT_ALLOW_PROTOCOL"] = "https:ssh";
        info.Environment["GIT_LFS_SKIP_SMUDGE"] = "1";
        info.Environment["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes";
        using var process = Process.Start(info) ?? throw new Failure(FailureKind.NotFound);
        process.StandardInput.Close();
        var output = process.StandardOutput.ReadToEndAsync(cancel);
        var error = await process.StandardError.ReadToEndAsync(cancel).ContinueWith(t => t.IsCompletedSuccessfully ? t.Result : "");
        try { await process.WaitForExitAsync(cancel); }
        catch (OperationCanceledException) { try { process.Kill(true); } catch (InvalidOperationException) { } throw; }
        _ = output;
        if (process.ExitCode != 0)
        {
            var last = error.Split('\n', StringSplitOptions.RemoveEmptyEntries).LastOrDefault()?.Trim() ?? "";
            var network = new[] { "Could not resolve host", "Failed to connect", "Connection timed out", "unable to access" }.Any(error.Contains);
            throw network && !error.Contains("404") && !error.Contains("403") ? new Failure(FailureKind.Network, last) : new Failure(FailureKind.NotFound);
        }
        return target;
    }
}
