using Folio.Core;
using Folio.Core.Retrieval;

namespace Folio.App;

public static partial class Api
{
    static void InstallRelations()
    {
        // References and related papers (REF-02…05).
        Bridge.OnAsync("links.addPdfs", async a =>
        {
            var item = a.Str("item");
            var group = M.Scope.GroupId;
            var paths = Pickers.OpenFiles("PDF|*.pdf").Where(p => p.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase)).ToList();
            if (paths.Count == 0) return;
            try { if (await M.Importer.ImportReferences(paths, item, group)) ExpandLinks(item, RelationKind.Reference); }
            catch (Exception e) when (e is not OutOfMemoryException) { M.Toasts.Show(e.Message, "warning"); }
        });
        Bridge.On("links.add", a =>
        {
            var (item, kind) = (a.Str("item"), Kind(a));
            M.Perform(() =>
            {
                var added = M.Library.Link(item, a.Strs("ids"), kind);
                ExpandLinks(item, kind);
                M.Toasts.Show(Loc.S("已关联 %lld 篇论文", added.Count), LinkedPapers.Icon(kind));
            });
            return null;
        });
        // Takes links away; the papers stay.
        Bridge.On("links.remove", a =>
        {
            M.Perform(() =>
            {
                M.Library.Unlink(a.Str("item"), a.Strs("ids"), Kind(a));
                M.Toasts.Show(Loc.S("已移除关联，论文仍在文献库中"), "unlink");
            });
            return null;
        });

        // What a paper cites and what is related to it, from OpenAlex (REF-06).
        Bridge.OnAsync("links.find", async a =>
        {
            if (!M.Snapshot.Items.TryGetValue(a.Str("item"), out var item)) return (object?)new { state = "notFound" };
            switch (await M.Linked.Network(item.Metadata))
            {
                case CitationNetworkResult.Found { Network: var network }:
                    var known = await M.Linked.Known(network.References.Concat(network.Related));
                    object List(IReadOnlyList<LinkedWork> works) => works.Select(w => new
                    {
                        id = w.Id, title = w.Metadata.Title, authors = AuthorFormatter.ListDisplay(w.Metadata.Authors), year = w.Metadata.Year, source = w.Metadata.Source,
                        pdf = w.Pdfs.Count > 0, known = known.GetValueOrDefault(w.Id),
                    }).ToList();
                    return new { state = "found", references = List(network.References), related = List(network.Related) };
                case CitationNetworkResult.NetworkError: return new { state = "offline" };
                default: return new { state = "notFound" };
            }
        });
        Bridge.OnAsync("links.save", async a =>
        {
            if (await M.Linked.Works(a.Strs("references")) is not { } references || await M.Linked.Works(a.Strs("related")) is not { } related)
                throw new IOException(Loc.S("网络错误，请稍后重试"));
            await M.Linked.Save(references, related, a.Str("item"), a.OptStr("group"));
        });

        // 关联图 (REF-09).
        Bridge.OnAsync("graph.data", async a =>
        {
            if (a.Bool("opened")) M.Graphs.Opened();
            var graph = await M.Graphs.Graph();
            M.Graphs.LookUp().Fire();
            return (object?)new
            {
                nodes = graph.Nodes, edges = graph.Edges, status = M.Graphs.Status, busy = M.Graphs.Busy,
                groups = M.Snapshot.GroupsForMenus().Select(g => new { id = g.Group.Id, name = g.Group.Name, depth = g.Depth, parentId = g.Group.ParentId, color = g.Group.ColorHex }),
            };
        });
        // A paper opened or shown from the graph in a window of its own.
        Bridge.On("window.showMain", _ => { App.BringToFront(); return null; });
        M.Linked.Added += ExpandLinks;
        M.Graphs.Changed += citations => App.EmitToDocuments("graph.changed", new { status = M.Graphs.Status, busy = M.Graphs.Busy, citations });
    }

    static RelationKind Kind(Args a) => RelationKinds.Parse(a.OptStr("kind")) ?? RelationKind.Reference;

    /// <summary>The list opens the paper's 参考文献 or 相关论文: papers were just added there.</summary>
    static void ExpandLinks(string item, RelationKind kind) => M.RunOnUi(() => App.Main?.Bridge.Emit("links.expand", new { item, kind = kind.Raw() }));
}
