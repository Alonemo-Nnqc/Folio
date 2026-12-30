using System.Collections.Concurrent;
using Folio.Core;
using Folio.Core.Retrieval;

namespace Folio.App;

/// <summary>Saves works found online into the library as papers linked to another, and fetches their free PDFs (REF-07/08), as
/// the macOS LinkedPapers.</summary>
public sealed class LinkedPapers(AppModel model)
{
    /// <summary>Publishers and arXiv are asked for a few at a time.</summary>
    const int Downloads = 3;

    /// <summary>What the lists shown last hold, by OpenAlex id: the page and the browser extension send back ids.</summary>
    readonly ConcurrentDictionary<string, LinkedWork> _works = [];

    /// <summary>A paper's list to open in the library (papers were just added there). On any thread.</summary>
    public event Action<string, RelationKind>? Added;

    public static string Title(RelationKind kind) => kind == RelationKind.Reference ? Loc.S("参考文献") : Loc.S("相关论文");
    /// <summary>The page's name for its icon.</summary>
    public static string Icon(RelationKind kind) => kind == RelationKind.Reference ? "references" : "link";

    public async Task<CitationNetworkResult> Network(Metadata metadata)
    {
        var engine = model.Importer.Engine;
        var result = await Task.Run(() => engine.CitationNetwork(metadata));
        if (result is CitationNetworkResult.Found { Network: var network })
        {
            if (_works.Count > 5000) _works.Clear();
            foreach (var work in network.References.Concat(network.Related)) _works[work.Id] = work;
        }
        return result;
    }

    /// <summary>The works with these ids, asked for again where the list is no longer known (Folio was restarted). Null when the
    /// network fails.</summary>
    public async Task<List<LinkedWork>?> Works(IReadOnlyList<string> ids)
    {
        var missing = ids.Where(id => !_works.ContainsKey(id)).ToList();
        if (missing.Count > 0)
        {
            var engine = model.Importer.Engine;
            if (await Task.Run(() => engine.LinkedWorks(missing)) is not { } found) return null;
            foreach (var work in found) _works[work.Id] = work;
        }
        return ids.Select(id => _works.GetValueOrDefault(id)).OfType<LinkedWork>().ToList();
    }

    /// <summary>The papers the library has already among the works, by work id.</summary>
    public Task<Dictionary<string, string>> Known(IEnumerable<LinkedWork> works)
    {
        var library = model.Library;
        return Task.Run(() =>
        {
            var known = new Dictionary<string, string>();
            foreach (var work in works) if (library.ExistingItem(work.Metadata) is { } id) known[work.Id] = id;
            return known;
        });
    }

    /// <summary>Papers for the works, in the 参考文献 subgroup of <paramref name="groupId"/>, linked to <paramref name="itemId"/>. Their PDFs
    /// follow in the background.</summary>
    public async Task Save(IReadOnlyList<LinkedWork> references, IReadOnlyList<LinkedWork> related, string itemId, string? groupId)
    {
        if (references.Count + related.Count == 0) return;
        var library = model.Library;
        var name = Title(RelationKind.Reference);
        int created = 0, known = 0;
        var wanted = new List<(string Id, IReadOnlyList<string> Pdfs)>();
        await Task.Run(() =>
        {
            var group = library.GroupForReferences(name, groupId);
            foreach (var (list, kind) in new[] { (references, RelationKind.Reference), (related, RelationKind.Related) })
            {
                var ids = new List<string>();
                foreach (var work in list)
                {
                    var outcome = library.CreateItem(work.Metadata, group);
                    if (outcome is CreateOutcome.Created) created++; else known++;
                    ids.Add(outcome.Id);
                    if (work.Pdfs.Count > 0 && outcome.Id != itemId && wanted.All(w => w.Id != outcome.Id) && !library.Files(outcome.Id).Any(f => f.IsPdf))
                        wanted.Add((outcome.Id, work.Pdfs));
                }
                library.Link(itemId, ids, kind);
            }
        });
        var shown = references.Count > 0 ? RelationKind.Reference : RelationKind.Related;
        Added?.Invoke(itemId, shown);
        var parts = new List<string> { Loc.S("已添加 %lld 篇论文", created) };
        if (known > 0) parts.Add(Loc.S("%lld 篇已在文献库，已关联", known));
        if (wanted.Count > 0) parts.Add(Loc.S("正在下载 %lld 篇 PDF…", wanted.Count));
        model.Toasts.Show(string.Join(Loc.S("，"), parts), Icon(shown));
        if (wanted.Count > 0) Download(wanted, library).Fire();
    }

    async Task Download(List<(string Id, IReadOnlyList<string> Pdfs)> wanted, Library library)
    {
        string mailto = model.Settings.CrossrefMailto;
        bool rename = model.Settings.AutoRenameFiles;
        int attached = 0;
        using (var gate = new SemaphoreSlim(Downloads))
            await Task.WhenAll(wanted.Select(async paper =>
            {
                await gate.WaitAsync();
                try
                {
                    if (library != model.Library || await Fetch(paper.Pdfs, paper.Id, library, mailto, rename) is not { } fileId) return;
                    Interlocked.Increment(ref attached);
                    // (Not translated by themselves, as single new papers may be: dozens would be, at the user's cost.)
                    model.RunOnUi(() => { if (library == model.Library) model.Ocr.RecognizeIfScannedFile(fileId); });
                }
                finally { gate.Release(); }
            }));
        if (library != model.Library) return;
        model.Importer.IndexFulltext();
        int failed = wanted.Count - attached;
        model.Toasts.Show(failed == 0 ? Loc.S("已下载 %lld 篇 PDF", attached) : Loc.S("已下载 %lld 篇 PDF，%lld 篇未能下载，可稍后手动添加", attached, failed),
                          attached == 0 ? "warning" : "download");
    }

    /// <summary>The first of the copies that can be had. Returns the file's id.</summary>
    static async Task<string?> Fetch(IReadOnlyList<string> pdfs, string itemId, Library library, string? mailto, bool rename)
    {
        foreach (var url in pdfs)
        {
            string file;
            try { file = await OpenAccessPdf.Download(url, mailto); }
            catch (Exception e) when (e is not OutOfMemoryException) { continue; }
            try { return (library.AddFiles([file], itemId, rename).FirstOrDefault() as AddFileOutcome.Added)?.FileId; }
            catch (Exception e) when (e is not OutOfMemoryException) { return null; } // The paper was deleted meanwhile, or the library closed.
            finally { try { Directory.Delete(Path.GetDirectoryName(file)!, true); } catch { } }
        }
        return null;
    }
}
