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

public sealed record ChatPaper(string Label, string ItemId, string Title, int PageCount, string? TextFile, string? AnnotationsFile,
                               string? NoteFile, string MetadataFile, int TextLength)
{
    /// <summary>The paper's PDF in the library (absolute; to look at a figure, render its page from it — never to change it).</summary>
    public string? PdfFile { get; init; }
}

/// <summary>The chat's working folder (the agent's cwd): the papers as text with page markers, their highlights, notes and
/// details, AGENTS.md / CLAUDE.md / GEMINI.md / QWEN.md and the reading skills. Rebuilt from the library at any time.</summary>
public sealed class ChatWorkspace(string folder, string language = "", IReadOnlyList<ReadingSkills.Skill>? skills = null, IReadOnlyList<string>? ownSkills = null)
{
    public string Folder { get; } = folder;
    /// <summary>Folio's skills that are on (设置 ▸ AI ▸ 阅读对话 ▸ 技能).</summary>
    public IReadOnlyList<ReadingSkills.Skill> Skills { get; } = skills ?? ReadingSkills.All;
    /// <summary>The user's own skills: folders with a SKILL.md, imported into Folio.</summary>
    public IReadOnlyList<string> OwnSkills { get; } = ownSkills ?? [];
    public string ContextFolder => Path.Combine(Folder, "context");
    public const int InlineLimit = 12_000;
    static readonly string[] InstructionFiles = ["AGENTS.md", "CLAUDE.md", "GEMINI.md", "QWEN.md"];
    static readonly string[] SkillFolders = [".agents/skills", ".claude/skills", ".qwen/skills", ".kiro/skills", ".cline/skills"];
    static readonly UTF8Encoding Utf8 = new(false);

    /// <summary>A group or tag with more papers than this goes as a list, not as every paper's text.</summary>
    public const int WholeCollectionLimit = 12;

    public List<ChatPaper> Prepare(IReadOnlyList<ChatContextItem> items, Library library)
    {
        Directory.CreateDirectory(ContextFolder);
        var snapshot = library.Snapshot();
        var papers = new List<ChatPaper>();
        var seen = new HashSet<string>();
        var extras = new List<string>();
        void AddPaper(string id)
        {
            if (!seen.Add(id) || !snapshot.Items.TryGetValue(id, out var item) || item.IsTrashed) return;
            papers.Add(WritePaper(item, $"P{papers.Count + 1}", snapshot, library));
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
                    extras.Add($"- {kind} “{entry.Label}” ({ids.Count} papers), listed in context/{name}; read a paper with the folio tools (`read_fulltext` with its item id)");
                    break;
                }
                case "selection":
                {
                    var name = $"selection-{index + 1}.md";
                    var text = "# Selected by the user" + (entry.Page is { } page ? $" (page {page})" : "") + "\n\n> " + entry.Ref.Replace("\n", "\n> ") + "\n";
                    File.WriteAllText(Path.Combine(ContextFolder, name), text, Utf8);
                    extras.Add($"- Selection: context/{name}");
                    break;
                }
                case "file": extras.Add($"- File the user added: {entry.Ref}"); break;
                case "url": extras.Add($"- Web page the user added: {entry.Ref}"); break;
            }
        }
        var instructions = Instructions(papers, extras, language, Skills, OwnSkills.Select(o => ChatSkillLibrary.Describe(o)).OfType<(string, string)>().ToList());
        foreach (var name in InstructionFiles) File.WriteAllText(Path.Combine(Folder, name), instructions, Utf8);
        WriteSkills(papers.Count > 0 || extras.Count > 0);
        return papers;
    }

    ChatPaper WritePaper(Item item, string label, LibrarySnapshot snapshot, Library library)
    {
        var name = $"{label} - {SafeName(item.Title)}";
        var originals = snapshot.FilesOf(item.Id).Where(f => f.TranslationOf == null).ToList();
        var pdf = originals.FirstOrDefault(f => f.Id == item.DefaultFileId && f.IsPdf) ?? originals.FirstOrDefault(f => f.IsPdf);
        var pages = new List<string>();
        if (pdf != null)
        {
            try
            {
                using var document = UglyToad.PdfPig.PdfDocument.Open(library.FilePath(pdf));
                for (int n = 1; n <= document.NumberOfPages; n++)
                {
                    try { pages.Add(PdfLines.PlainText(document.GetPage(n))); } catch { pages.Add(""); }
                }
            }
            catch { pages.Clear(); }
        }
        var body = new StringBuilder($"# {item.Title}\n\n");
        var authors = AuthorFormatter.ListDisplay(item.Authors);
        if (authors.Length > 0) body.Append(authors).Append(item.Year is { } y ? $", {y}" : "").Append("\n\n");
        if (pages.Count > 0)
            for (int i = 0; i < pages.Count; i++) body.Append($"<!-- page {i + 1} -->\n{pages[i].Trim()}\n\n");
        else if (originals.FirstOrDefault(f => f.IsMarkdown) is { } markdown)
        {
            try { body.Append(library.Text(markdown.Id)); } catch { }
        }
        else if (!string.IsNullOrEmpty(item.Abstract)) body.Append($"(No full text in Folio; the abstract:)\n\n{item.Abstract}\n");
        var text = body.ToString();
        File.WriteAllText(Path.Combine(ContextFolder, name + ".md"), text, Utf8);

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
        if (pages.Count > 0) details["pageCount"] = pages.Count;
        File.WriteAllText(Path.Combine(ContextFolder, name + ".json"), Json.Encode(new JsonObject(details.OrderBy(p => p.Key, StringComparer.Ordinal)
            .Select(p => new KeyValuePair<string, JsonNode?>(p.Key, p.Value?.DeepClone()))), pretty: true), Utf8);
        return new ChatPaper(label, item.Id, item.Title, pages.Count, $"context/{name}.md",
            annotationsFile == null ? null : $"context/{annotationsFile}", noteFile == null ? null : $"context/{noteFile}", $"context/{name}.json", text.Length)
            { PdfFile = pdf == null ? null : library.FilePath(pdf) };
    }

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
                                      IReadOnlyList<ReadingSkills.Skill>? skills = null, IReadOnlyList<(string Name, string Description)>? ownSkills = null)
    {
        var text = new StringBuilder("""
            # Folio reading chat

            The user is reading research papers in Folio, their reference manager, and talks with you about them. The
            papers of this chat are in `context/` as plain text, with a `<!-- page N -->` marker before each page.

            ## What Folio needs from your answers


            """);
        // Citations and figures only mean something with papers to cite.
        text.Append(papers.Count == 0 ? ReadingSkills.GeneralRule : ReadingSkills.CitationRule).Append('\n');
        text.Append(language switch
        {
            "zh-Hans" => "- Answer in Simplified Chinese; keep technical terms in English where that is usual.\n",
            "en" => "- Answer in English.\n",
            _ => "",
        });
        text.Append("\n## Context\n\n");
        if (papers.Count == 0 && extras.Count == 0)
            text.Append("No paper is attached to this chat. The user's Folio library is available through the `folio` tools (search_library, read_fulltext…).\n\n");
        foreach (var paper in papers)
        {
            text.Append($"- **{paper.Label}**: {paper.Title}");
            if (paper.PageCount > 0) text.Append($" ({paper.PageCount} pages)");
            text.Append('\n');
            if (paper.TextFile != null) text.Append($"  - text: `{paper.TextFile}`\n");
            if (paper.AnnotationsFile != null) text.Append($"  - the user's highlights and comments: `{paper.AnnotationsFile}`\n");
            if (paper.NoteFile != null) text.Append($"  - the user's note: `{paper.NoteFile}`\n");
            text.Append($"  - details (authors, venue, DOI, Folio item id): `{paper.MetadataFile}`\n");
            if (paper.PdfFile != null) text.Append($"  - the PDF, to look at a figure or a page (read it, do not change it): `{paper.PdfFile}`\n");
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

    /// <summary>What goes with the first message: the papers, the selections, and the full text of short papers.</summary>
    public static string Manifest(IReadOnlyList<ChatPaper> papers, IReadOnlyList<ChatContextItem> extras, string workspace)
    {
        if (papers.Count == 0 && extras.Count == 0) return "";
        var text = new StringBuilder("[Context for this chat — see AGENTS.md]\n");
        foreach (var paper in papers)
        {
            text.Append($"- {paper.Label}: {paper.Title}");
            if (paper.TextFile != null) text.Append($" — {paper.TextFile}");
            text.Append('\n');
        }
        foreach (var extra in extras.Where(e => e.Kind == "selection"))
            text.Append("- The user selected" + (extra.Page is { } page ? $" on page {page}" : "") + $": \"{extra.Ref}\"\n");
        foreach (var extra in extras.Where(e => e.Kind is "file" or "url")) text.Append($"- {extra.Label}: {extra.Ref}\n");
        var total = papers.Sum(p => p.TextLength);
        if (total > 0 && total <= InlineLimit)
            foreach (var paper in papers)
            {
                if (paper.TextFile == null) continue;
                try { text.Append($"\n[{paper.Label} full text]\n{File.ReadAllText(Path.Combine(workspace, paper.TextFile))}\n"); } catch { }
            }
        return text.ToString();
    }
}
