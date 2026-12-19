using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Folio.Core.Agent;
using Folio.Core.Retrieval;

namespace Folio.Core.Chat;

// Port of macos/.../FolioChat/ChatWorkspace.swift.

/// <summary>One thing a chat reads (CHAT-05).</summary>
public sealed record ChatContextItem(string Kind, string Ref, string Label, int? Page = null, string? ItemId = null)
{
    public string Id => $"{Kind}:{Ref}";

    /// <summary>How it is stored (chatContext.ref): a selection keeps its page and paper as JSON.</summary>
    public string StoredRef
    {
        get
        {
            if (Kind != "selection") return Ref;
            var o = new JsonObject { ["text"] = Ref };
            if (ItemId != null) o["item"] = ItemId;
            if (Page != null) o["page"] = Page;
            return Json.Encode(new JsonObject(o.OrderBy(p => p.Key).Select(p => new KeyValuePair<string, JsonNode?>(p.Key, p.Value?.DeepClone()))));
        }
    }

    public static ChatContextItem FromRecord(ChatContextRecord record)
    {
        if (record.Kind != "selection") return new ChatContextItem(record.Kind, record.Ref, record.Label);
        try
        {
            var o = JsonNode.Parse(record.Ref);
            return new ChatContextItem("selection", o.At("text").Str() ?? record.Ref, record.Label, o.At("page").Int(), o.At("item").Str());
        }
        catch (JsonException) { return new ChatContextItem("selection", record.Ref, record.Label); }
    }
}

/// <summary>A paper as the agent sees it. DocumentFile: its own file as it is in the library (its PDF, or a Markdown document),
/// relative to the chat's folder like the others.</summary>
public sealed record ChatPaper(string Label, string ItemId, string Title, int PageCount, string? DocumentFile, string? AnnotationsFile,
                               string? NoteFile, string MetadataFile);

/// <summary>A document that goes to the agent with a message: the file itself, not text taken out of it (CHAT-22). Id: the
/// paper's item id, or the path of a file the user added.</summary>
public sealed record ChatAttachment(string Id, string Path, int PageCount, long ByteCount)
{
    /// <summary>What one message carries at most (agents' services refuse larger requests); the rest the agent opens itself.</summary>
    public const long ByteLimit = 15_000_000;
    public const int PageLimit = 100;

    /// <summary>Those that fit in one message, in order.</summary>
    public static List<ChatAttachment> Fitting(IEnumerable<ChatAttachment> all)
    {
        long bytes = 0;
        int pages = 0;
        var fitting = new List<ChatAttachment>();
        foreach (var file in all)
        {
            if (file.ByteCount <= 0 || bytes + file.ByteCount > ByteLimit || pages + file.PageCount > PageLimit) continue;
            bytes += file.ByteCount;
            pages += file.PageCount;
            fitting.Add(file);
        }
        return fitting;
    }
}

/// <summary>The chat's working folder (the agent's cwd): the papers' own files (copies of their PDFs), their highlights, notes and
/// details, AGENTS.md / CLAUDE.md / GEMINI.md / QWEN.md and the reading skills. Rebuilt from the library at any time.</summary>
public sealed class ChatWorkspace(string folder, string language = "", IReadOnlyList<ReadingSkills.Skill>? skills = null, IReadOnlyList<string>? ownSkills = null,
                                  AgentMemory? memory = null, bool memoryUpdates = true)
{
    public string Folder { get; } = folder;
    /// <summary>The rules and the memory all agents share; null leaves them out.</summary>
    public AgentMemory? Memory { get; } = memory;
    /// <summary>Folio's skills that are on (设置 ▸ AI ▸ 阅读对话 ▸ 技能).</summary>
    public IReadOnlyList<ReadingSkills.Skill> Skills { get; } = skills ?? ReadingSkills.All;
    /// <summary>The user's own skills: folders with a SKILL.md, imported into Folio.</summary>
    public IReadOnlyList<string> OwnSkills { get; } = ownSkills ?? [];
    public string ContextFolder => Path.Combine(Folder, "context");
    static readonly string[] InstructionFiles = ["AGENTS.md", "CLAUDE.md", "GEMINI.md", "QWEN.md"];
    static readonly string[] SkillFolders = [".agents/skills", ".claude/skills", ".qwen/skills", ".kiro/skills", ".cline/skills"];
    static readonly UTF8Encoding Utf8 = new(false);

    /// <summary>A group or tag with more papers than this goes as a list, not as every paper.</summary>
    public const int WholeCollectionLimit = 12;

    public List<ChatPaper> Prepare(IReadOnlyList<ChatContextItem> items, Library library)
    {
        Directory.CreateDirectory(ContextFolder);
        var snapshot = library.Snapshot();
        var papers = new List<ChatPaper>();
        var seen = new HashSet<string>();
        var extras = new List<string>();
        var written = new HashSet<string>();
        void AddPaper(string id)
        {
            if (!seen.Add(id) || !snapshot.Items.TryGetValue(id, out var item) || item.IsTrashed) return;
            var paper = WritePaper(item, $"P{papers.Count + 1}", snapshot, library);
            foreach (var file in new[] { paper.DocumentFile, paper.AnnotationsFile, paper.NoteFile, paper.MetadataFile })
                if (file != null) written.Add(Path.GetFileName(file));
            papers.Add(paper);
        }
        for (int index = 0; index < items.Count; index++)
        {
            var entry = items[index];
            switch (entry.Kind)
            {
                case "item" or "annotations" or "note": AddPaper(entry.Ref); break;
                case "group" or "tag":
                {
                    var ids = (entry.Kind == "group"
                        ? snapshot.GroupAndDescendants(entry.Ref).SelectMany(g => snapshot.GroupItems.GetValueOrDefault(g) ?? []).Distinct()
                        : snapshot.TagItems.GetValueOrDefault(entry.Ref) ?? []).Order(StringComparer.Ordinal)
                        .Where(id => snapshot.Items.TryGetValue(id, out var it) && !it.IsTrashed).ToList();
                    if (ids.Count <= WholeCollectionLimit)
                    {
                        foreach (var id in ids) AddPaper(id);
                        break;
                    }
                    // A large group or tag (CHAT-17): its list only; the agent reads the papers it needs with the tools.
                    var kind = entry.Kind == "group" ? "Group" : "Tag";
                    var name = $"{kind.ToLowerInvariant()}-{index + 1} - {SafeName(entry.Label)}.md";
                    var text = new System.Text.StringBuilder($"# {kind} “{entry.Label}”: {ids.Count} papers\n\n");
                    foreach (var id in ids)
                    {
                        var item = snapshot.Items[id];
                        text.Append($"- {item.Title}" + (item.Year is { } y ? $" ({y})" : "") + $" — item id `{id}`\n");
                    }
                    File.WriteAllText(Path.Combine(ContextFolder, name), text.ToString(), Utf8);
                    written.Add(name);
                    extras.Add($"- {kind} “{entry.Label}” ({ids.Count} papers), listed in context/{name}; read a paper with the folio tools (`read_fulltext` with its item id)");
                    break;
                }
                case "selection":
                {
                    var name = $"selection-{index + 1}.md";
                    var text = "# Selected by the user" + (entry.Page is { } page ? $" (page {page})" : "") + "\n\n> " + entry.Ref.Replace("\n", "\n> ") + "\n";
                    File.WriteAllText(Path.Combine(ContextFolder, name), text, Utf8);
                    written.Add(name);
                    extras.Add($"- Selection: context/{name}");
                    break;
                }
                case "file": extras.Add($"- File the user added: {entry.Ref}"); break;
                case "url": extras.Add($"- Web page the user added: {entry.Ref}"); break;
            }
        }
        // Files of an earlier time that are not needed any more; what an agent or the user put there stays.
        foreach (var old in Directory.GetFiles(ContextFolder).Where(f => Ours.IsMatch(Path.GetFileName(f)) && !written.Contains(Path.GetFileName(f))))
            try { File.Delete(old); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        var instructions = Instructions(papers, extras, language, Skills, OwnSkills.Select(o => ChatSkillLibrary.Describe(o) is { } d ? (Path.GetFileName(o), d.Description) : ((string, string)?)null).OfType<(string, string)>().ToList(), MemoryInstructions);
        foreach (var name in InstructionFiles) File.WriteAllText(Path.Combine(Folder, name), instructions, Utf8);
        WriteSkills(papers.Count > 0 || extras.Count > 0);
        return papers;
    }

    /// <summary>A name Folio gives in context/.</summary>
    static readonly System.Text.RegularExpressions.Regex Ours = new(@"^(P\d+ - .*\.(md|json|pdf)|selection-\d+\.md|(group|tag)-\d+ - .*\.md)$");

    /// <summary>`source` at `target`, unless it is there already as it is now.</summary>
    static void Copy(string source, string target)
    {
        var now = new FileInfo(source);
        var there = new FileInfo(target);
        if (there.Exists && there.Length == now.Length && there.LastWriteTimeUtc == now.LastWriteTimeUtc) return;
        File.Copy(source, target, true);
        File.SetAttributes(target, FileAttributes.Normal);
    }

    static int PageCountOf(string path)
    {
        try { using var document = UglyToad.PdfPig.PdfDocument.Open(path); return document.NumberOfPages; }
        catch { return 0; }
    }

    // MARK: Attachments

    /// <summary>The documents of a chat: its papers' PDFs, and PDFs the user added from disk.</summary>
    public List<ChatAttachment> Attachments(IEnumerable<ChatPaper> papers, IEnumerable<ChatContextItem> extras) =>
        papers.Where(p => p.DocumentFile != null).Select(p => (Id: p.ItemId, File: Path.Combine(Folder, p.DocumentFile!.Replace('/', Path.DirectorySeparatorChar)), Pages: p.PageCount))
            .Concat(extras.Where(e => e.Kind == "file").Select(e => (Id: e.Ref, File: e.Ref, Pages: 0)))
            .Where(f => f.File.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase) && File.Exists(f.File))
            .Select(f => new ChatAttachment(f.Id, f.File, f.Pages > 0 ? f.Pages : PageCountOf(f.File), new FileInfo(f.File).Length)).ToList();

    /// <summary>The documents each agent session has been given, so that a chat continued later does not send them again.</summary>
    string GivenFile => Path.Combine(Folder, "attached.json");

    Dictionary<string, List<string>> GivenBySession()
    {
        try { return JsonSerializer.Deserialize<Dictionary<string, List<string>>>(File.ReadAllText(GivenFile)) ?? []; }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return []; }
    }

    public HashSet<string> Given(string? session) => session != null && GivenBySession().TryGetValue(session, out var ids) ? [.. ids] : [];

    public void Remember(IEnumerable<string> given, string session)
    {
        var all = GivenBySession();
        all[session] = (all.GetValueOrDefault(session) ?? []).Union(given).Order(StringComparer.Ordinal).ToList();
        try { File.WriteAllText(GivenFile, JsonSerializer.Serialize(all), Utf8); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>The name each agent session was last given (the chat's title).</summary>
    string TitlesFile => Path.Combine(Folder, "session-titles.json");

    Dictionary<string, string> Titles()
    {
        try { return JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(TitlesFile)) ?? []; }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return []; }
    }

    public string? TitleOf(string session) => Titles().GetValueOrDefault(session);

    public void RememberTitle(string title, string session)
    {
        var all = Titles();
        if (all.GetValueOrDefault(session) == title) return;
        all[session] = title;
        try { File.WriteAllText(TitlesFile, JsonSerializer.Serialize(all), Utf8); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    ChatPaper WritePaper(Item item, string label, LibrarySnapshot snapshot, Library library)
    {
        var name = $"{label} - {SafeName(item.Title)}";
        var originals = snapshot.FilesOf(item.Id).Where(f => f.TranslationOf == null).ToList();
        var pdf = originals.FirstOrDefault(f => f.Id == item.DefaultFileId && f.IsPdf) ?? originals.FirstOrDefault(f => f.IsPdf);
        // Its own file, whole: figures, tables and equations are lost in extracted text. A copy, so that nothing an agent does
        // reaches the library's.
        var original = pdf ?? originals.FirstOrDefault(f => f.IsMarkdown) ?? originals.FirstOrDefault();
        string? documentFile = null;
        if (original != null)
        {
            var source = library.FilePath(original);
            var target = name + Path.GetExtension(source).ToLowerInvariant();
            try { Copy(source, Path.Combine(ContextFolder, target)); documentFile = target; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        int pageCount = pdf == null ? 0 : PageCountOf(library.FilePath(pdf));

        string? annotationsFile = null;
        if (pdf != null && PdfAnnotations.Read(library.FilePath(pdf)) is { Count: > 0 } annotations)
        {
            var list = new StringBuilder($"# Highlights and notes in {item.Title}\n\n");
            foreach (var a in annotations)
            {
                list.Append($"- page {a.Page}, {a.Kind} ({a.ColorHex})");
                if (!string.IsNullOrEmpty(a.Text)) list.Append($": \"{a.Text}\"");
                if (!string.IsNullOrEmpty(a.Comment)) list.Append($" — comment: {a.Comment}");
                list.Append('\n');
            }
            annotationsFile = name + ".annotations.md";
            File.WriteAllText(Path.Combine(ContextFolder, annotationsFile), list.ToString(), Utf8);
        }
        string? noteFile = null;
        if (library.Note(item.Id) is { } note && note.Trim().Length > 0)
        {
            noteFile = name + ".note.md";
            File.WriteAllText(Path.Combine(ContextFolder, noteFile), note, Utf8);
        }
        var details = new JsonObject
        {
            ["label"] = label, ["folioItemId"] = item.Id, ["title"] = item.Title, ["type"] = item.Type.Raw(),
            ["authors"] = new JsonArray([.. item.Authors.Select(a => (JsonNode)JsonValue.Create(AuthorFormatter.Full(a)))]),
        };
        if (item.Year is { } year) details["year"] = year;
        if (item.Source != null) details["venue"] = item.Source;
        if (item.Doi != null) details["doi"] = item.Doi;
        if (item.ArxivId != null) details["arxiv"] = item.ArxivId;
        if (item.Url != null) details["url"] = item.Url;
        if (item.CitationKey != null) details["citationKey"] = item.CitationKey;
        if (item.Abstract != null) details["abstract"] = item.Abstract;
        if (pageCount > 0) details["pageCount"] = pageCount;
        File.WriteAllText(Path.Combine(ContextFolder, name + ".json"), Json.Encode(new JsonObject(details.OrderBy(p => p.Key, StringComparer.Ordinal)
            .Select(p => new KeyValuePair<string, JsonNode?>(p.Key, p.Value?.DeepClone()))), pretty: true), Utf8);
        return new ChatPaper(label, item.Id, item.Title, pageCount, documentFile == null ? null : $"context/{documentFile}",
            annotationsFile == null ? null : $"context/{annotationsFile}", noteFile == null ? null : $"context/{noteFile}", $"context/{name}.json");
    }

    /// <summary>What the chat's instructions say of the shared rules and memory.</summary>
    string MemoryInstructions => Memory?.Instructions(memoryUpdates) ?? "";

    /// <summary>The instructions as they are in the folder, for agents that may not read them there.</summary>
    public string InstructionsToSend()
    {
        var file = Path.Combine(Folder, InstructionFiles[0]);
        if (!File.Exists(file)) return "";
        return "[Folio's instructions for this chat (AGENTS.md in your working folder)]\n\n" + File.ReadAllText(file) + "\n[End of the instructions. The user's message follows.]\n\n";
    }

    /// <summary>The rules and memory each agent session last had, as a fingerprint.</summary>
    string MemoryFile => Path.Combine(Folder, "session-memory.json");

    Dictionary<string, string> Memories()
    {
        try { return JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(MemoryFile)) ?? []; }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return []; }
    }

    /// <summary>The fingerprint of the shared rules and memory as they are now ("" when there are none).</summary>
    public string MemoryNow() => Memory?.Contents is { Length: > 0 } contents
        ? Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes(contents))) : "";

    public string MemoryOf(string session) => Memories().GetValueOrDefault(session) ?? "";

    public void RememberMemory(string memory, string session)
    {
        var all = Memories();
        if ((all.GetValueOrDefault(session) ?? "") == memory) return;
        all[session] = memory;
        try { File.WriteAllText(MemoryFile, JsonSerializer.Serialize(all), Utf8); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>Said with the next message when the rules or the memory changed while the agent's session went on.</summary>
    public string MemoryNews() => "[The user's rules or the shared memory changed. This is how they are now.]\n\n" + MemoryInstructions + "\n";

    /// <summary>A file name from a title: no path separators, reserved or control characters, at most 60 characters.</summary>
    public static string SafeName(string title)
    {
        var cleaned = new string(title.Select(c => "/\\:*?\"<>|".Contains(c) || char.IsControl(c) ? ' ' : c).ToArray());
        var text = string.Join(' ', cleaned.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
        return text.Length == 0 ? "Untitled" : text[..Math.Min(60, text.Length)].Trim();
    }

    /// <summary>The instructions every agent reads: where the papers are, and what Folio needs from an answer to show it
    /// (citations, math, figures). How to explain is left to the agent and the skills. As on macOS.</summary>
    public static string Instructions(IReadOnlyList<ChatPaper> papers, IReadOnlyList<string> extras, string language,
                                      IReadOnlyList<ReadingSkills.Skill>? skills = null, IReadOnlyList<(string Id, string Description)>? ownSkills = null, string memory = "")
    {
        var text = new StringBuilder("""
            # Folio reading chat

            The user is reading research papers in Folio, their reference manager, and talks with you about them. The
            papers of this chat are in `context/`: the original documents, as the user has them.

            Read a paper from its PDF, with its figures, tables and equations. When it came attached to a message, you have it
            already; otherwise open the file with whatever you have for PDFs. To look at a page (a figure, a table, an
            equation), the `folio` tool `view_page` gives it as an image, also enlarged in part; do not render pages yourself when
            you have that tool. Read all of the paper before you explain it. Only when you cannot open PDFs at all, the `folio` tool `read_fulltext` gives its text by page:
            go on from `next_start_page` until the end.

            ## What Folio needs from your answers


            """);
        // Citations and figures only mean something with papers to cite.
        var rule = papers.Count == 0 ? ReadingSkills.GeneralRule : ReadingSkills.CitationRule;
        // How to write a figure is in its skill: nothing about it when that is off.
        if (!(skills ?? ReadingSkills.All).Any(k => k.Id == "figure-tour") && rule.IndexOf("- **Figures.**", StringComparison.Ordinal) is var start and >= 0
            && rule.IndexOf("\n- ", start + 1, StringComparison.Ordinal) is var end and >= 0)
            rule = rule.Remove(start, end + 1 - start);
        text.Append(rule).Append('\n');
        text.Append(language switch
        {
            "zh-Hans" => "- Answer in Simplified Chinese; keep technical terms in English where that is usual.\n",
            "en" => "- Answer in English.\n",
            _ => "",
        });
        if (memory.Length > 0) text.Append('\n').Append(memory);
        text.Append("\n## Context\n\n");
        if (papers.Count == 0 && extras.Count == 0)
            text.Append("No paper is attached to this chat. The user's Folio library is available through the `folio` tools (search_library, read_fulltext…).\n\n");
        foreach (var paper in papers)
        {
            text.Append($"- **{paper.Label}**: {paper.Title}");
            if (paper.PageCount > 0) text.Append($" ({paper.PageCount} pages)");
            text.Append('\n');
            text.Append(paper.DocumentFile != null ? $"  - the document: `{paper.DocumentFile}`\n" : "  - no file in Folio; its abstract is in the details\n");
            if (paper.AnnotationsFile != null) text.Append($"  - the user's highlights and comments: `{paper.AnnotationsFile}`\n");
            if (paper.NoteFile != null) text.Append($"  - the user's note: `{paper.NoteFile}`\n");
            text.Append($"  - details (authors, venue, DOI, Folio item id): `{paper.MetadataFile}`\n");
        }
        foreach (var extra in extras) text.Append(extra).Append('\n');
        text.Append("""

            The `folio` tools (when connected) reach the whole library and the reader: `get_reader_state` tells which page the
            user is on and what they selected; `go_to_page` shows a page to the user. Tools that change the library need the
            user's permission.


            """);
        // The skills are not listed here: agents that know skills see them themselves, and the others read one when a
        // request calls for it (as on macOS).
        if ((skills ?? ReadingSkills.All).Count > 0 || (ownSkills?.Count ?? 0) > 0)
            text.Append("\nGuides for reading tasks are in `.agents/skills/` (a folder each, with a SKILL.md that starts with what it is for). Read one only when the user's request calls for it.\n");
        // The user's own are named: they know them by name, and not every agent looks for skills by itself.
        if (ownSkills is { Count: > 0 })
        {
            text.Append("\nThe user added these. When a request names or matches one, open `.agents/skills/<name>/SKILL.md` before you answer and follow it; do not guess what it says:\n");
            foreach (var (id, description) in ownSkills)
            {
                var about = string.Join(' ', description.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
                text.Append($"- `{id}`").Append(about.Length == 0 ? "" : ": " + (about.Length > 240 ? about[..240] + "…" : about)).Append('\n');
            }
        }
        return text.ToString();
    }

    /// <summary>Folio's skills that are on, and the user's own, in every agent's skill folder; skills turned off since
    /// the last time are taken away.</summary>
    void WriteSkills(bool hasPapers)
    {
        // Without a paper, only the library's skills: reading a paper needs one.
        var skills = hasPapers ? Skills : Skills.Where(k => k.Place == "library").ToList();
        var names = skills.Select(k => k.Id).Concat(OwnSkills.Select(Path.GetFileName)).ToHashSet();
        foreach (var root in SkillFolders)
        {
            var rootFolder = Path.Combine(Folder, root);
            if (Directory.Exists(rootFolder))
                foreach (var old in Directory.GetDirectories(rootFolder).Where(d => !names.Contains(Path.GetFileName(d))))
                    try { Directory.Delete(old, true); } catch (IOException) { }
            foreach (var skill in skills)
            {
                var folder = Path.Combine(rootFolder, skill.Id);
                Directory.CreateDirectory(folder);
                File.WriteAllText(Path.Combine(folder, "SKILL.md"), skill.Markdown, Utf8);
            }
            foreach (var own in OwnSkills.Where(o => File.Exists(Path.Combine(o, "SKILL.md"))))
            {
                var target = Path.Combine(rootFolder, Path.GetFileName(own));
                if (Directory.Exists(target)) Directory.Delete(target, true);
                CopyFolder(own, target);
            }
        }
    }

    internal static void CopyFolder(string source, string target)
    {
        Directory.CreateDirectory(target);
        foreach (var file in Directory.GetFiles(source)) File.Copy(file, Path.Combine(target, Path.GetFileName(file)), true);
        foreach (var child in Directory.GetDirectories(source)) CopyFolder(child, Path.Combine(target, Path.GetFileName(child)));
    }

    /// <summary>What is said with the first message (and after context was added): the papers and the selections. The documents
    /// themselves go along as attachments where the agent takes them.</summary>
    public static string Manifest(IReadOnlyList<ChatPaper> papers, IReadOnlyList<ChatContextItem> extras)
    {
        if (papers.Count == 0 && extras.Count == 0) return "";
        var text = new StringBuilder("[Context for this chat — see AGENTS.md]\n");
        foreach (var paper in papers)
        {
            text.Append($"- {paper.Label}: {paper.Title}");
            if (paper.DocumentFile != null) text.Append($" — {paper.DocumentFile}");
            text.Append('\n');
        }
        if (papers.Any(p => p.DocumentFile != null))
            text.Append("These are the original documents. Any that you do not see attached to this message, open from its file.\n");
        foreach (var extra in extras.Where(e => e.Kind == "selection"))
            text.Append("- The user selected" + (extra.Page is { } page ? $" on page {page}" : "") + $": \"{extra.Ref}\"\n");
        foreach (var extra in extras.Where(e => e.Kind is "file" or "url")) text.Append($"- {extra.Label}: {extra.Ref}\n");
        return text.ToString();
    }
}
