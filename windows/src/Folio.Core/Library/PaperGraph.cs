namespace Folio.Core;

/// <summary>The library's papers and how they are linked, for the graph (REF-09). Encoded as the page that draws it reads it.</summary>
public sealed class PaperGraph
{
    /// <param name="Status">0 unread, 1 reading, 2 read.</param>
    public sealed record Node(string Id, string Title, string Authors, int? Year, string Venue, IReadOnlyList<string> Groups, int Status, bool HasFile);

    /// <param name="From">The paper that cites, for a reference.</param>
    /// <param name="Auto">Found through OpenAlex rather than noted by the user.</param>
    public sealed record Edge(string From, string To, string Kind, bool Auto);

    public List<Node> Nodes { get; }
    public List<Edge> Edges { get; } = [];

    public PaperGraph(LibrarySnapshot s, IReadOnlyList<CitationRecord> records)
    {
        Nodes = s.Items.Values.Where(i => !i.IsTrashed && s.TracksReading(i)).OrderBy(i => i.DateAdded).ThenBy(i => i.Id, StringComparer.Ordinal)
            .Select(i => new Node(i.Id, i.Title, AuthorFormatter.ListDisplay(i.Authors), i.Year, i.Source ?? "",
                                  (s.ItemGroups.GetValueOrDefault(i.Id) ?? []).Order(StringComparer.Ordinal).ToList(), (int)i.ReadStatus, s.FilesOf(i.Id).Count > 0)).ToList();
        var ids = Nodes.Select(n => n.Id).ToHashSet();
        var cites = new HashSet<(string, string)>();
        foreach (var node in Nodes)
        {
            foreach (var other in s.Linked(node.Id, RelationKind.Reference).Where(ids.Contains))
            {
                cites.Add((node.Id, other));
                Edges.Add(new(node.Id, other, RelationKind.Reference.Raw(), false));
            }
            // Listed under both; one line.
            foreach (var other in s.Linked(node.Id, RelationKind.Related).Where(o => ids.Contains(o) && string.CompareOrdinal(node.Id, o) < 0))
                Edges.Add(new(node.Id, other, RelationKind.Related.Raw(), false));
        }
        var known = records.Where(r => ids.Contains(r.ItemId)).OrderBy(r => r.ItemId, StringComparer.Ordinal).ToList();
        var byWork = known.Where(r => r.WorkId.Length > 0).ToLookup(r => r.WorkId, r => r.ItemId);
        foreach (var record in known)
            foreach (var other in record.Cited.SelectMany(work => byWork[work]))
                if (other != record.ItemId && cites.Add((record.ItemId, other))) Edges.Add(new(record.ItemId, other, RelationKind.Reference.Raw(), true));
    }
}
