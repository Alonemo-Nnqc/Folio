using Folio.Core.Citation;

namespace Folio.Core.Word;

/// <summary>Connects the Word add-in's document sync requests to the CSL renderer.</summary>
public static class WordDocumentSync
{
    /// <summary>
    /// Formats the citation fields of one Word document. Styles fall back to <paramref name="defaultStyle"/>; BibTeX is
    /// never a Word style. Fields whose instruction is malformed are skipped rather than reported empty.
    /// </summary>
    public static WordSyncResponse Format(WordSyncRequest request, CslRenderer renderer, Func<string, CitationEntry?> resolve, CitationStyle defaultStyle)
    {
        var style = request.Style is { } requested && requested != CitationStyle.Bibtex ? requested : defaultStyle;
        if (style == CitationStyle.Bibtex) style = CitationStyle.Gbt7714;

        var parsed = new List<(int FieldIndex, WordCitationCluster Cluster)>();
        foreach (var field in request.Clusters ?? [])
        {
            if (!WordFields.TryParseCitation(field.Instruction, out var cluster) || cluster == null) continue;
            // A cluster whose items all disappeared (or an empty payload) would make citeproc print
            // "[NO_PRINTED_FORM]"; leave those fields as they are instead.
            var usable = cluster.Items.Where(item => HasData(item, resolve)).ToList();
            if (usable.Count == 0) continue;
            if (usable.Count != cluster.Items.Count)
                cluster = new WordCitationCluster { Version = cluster.Version, Id = cluster.Id, Items = usable };
            parsed.Add((field.FieldIndex, cluster));
        }

        var response = new WordSyncResponse
        {
            Ok = true,
            Style = style,
            SessionId = request.SessionId,
            DocumentName = request.DocumentName,
        };
        if (parsed.Count == 0) return response;

        var formatted = renderer.FormatDocument(new WordFormatRequest
        {
            Style = style,
            Clusters = parsed.Select(p => p.Cluster).ToList(),
            IncludeBibliography = request.IncludeBibliography,
        }, resolve);

        for (int i = 0; i < parsed.Count && i < formatted.Clusters.Count; i++)
        {
            var result = formatted.Clusters[i];
            response.Clusters.Add(new WordFieldClusterResult
            {
                FieldIndex = parsed[i].FieldIndex,
                ClusterId = result.Id,
                PlainText = result.PlainText,
                Runs = result.Runs,
            });
        }
        response.Bibliography = formatted.Bibliography;
        response.Items = formatted.Items;
        return response;
    }

    static bool HasData(WordCitationItem item, Func<string, CitationEntry?> resolve) =>
        !string.IsNullOrWhiteSpace(item.Id)
        && (resolve(item.Id) != null || (item.ItemData != null && CslJsonMapper.FromCsl(item.ItemData) != null));

    /// <summary>
    /// Builds the field code for a quick citation: the items are added to the cluster in
    /// <paramref name="request"/>.ExistingInstruction when there is one, skipping duplicates and unknown items.
    /// </summary>
    public static WordQuickCiteResponse BuildQuickCite(WordQuickCiteRequest request, Func<string, CitationEntry?> resolve)
    {
        WordCitationCluster cluster;
        if (!string.IsNullOrWhiteSpace(request.ExistingInstruction)
            && WordFields.TryParseCitation(request.ExistingInstruction, out var existing) && existing != null)
        {
            cluster = existing;
        }
        else
        {
            cluster = new WordCitationCluster { Id = NewClusterId() };
        }

        foreach (var id in request.ItemIds ?? [])
        {
            if (string.IsNullOrWhiteSpace(id)) continue;
            if (cluster.Items.Any(i => string.Equals(i.Id, id, StringComparison.Ordinal))) continue;
            if (resolve(id) is not { } entry) continue;
            cluster.Items.Add(WordCitationItem.FromEntry(entry));
        }

        if (cluster.Items.Count == 0)
            return new WordQuickCiteResponse { Ok = false, Error = Loc.S("没有可引用的文献") };
        return new WordQuickCiteResponse { Ok = true, Instruction = WordFields.CitationInstruction(cluster) };
    }

    public static string NewClusterId() => "c" + Guid.NewGuid().ToString("N")[..8];
}
