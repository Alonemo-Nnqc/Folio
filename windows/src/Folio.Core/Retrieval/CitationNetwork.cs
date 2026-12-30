using System.Text.Json;
using System.Text.RegularExpressions;

namespace Folio.Core.Retrieval;

/// <summary>A work cited by a paper, or related to it (REF-06).</summary>
/// <param name="Id">OpenAlex's id, e.g. "W2194775991".</param>
/// <param name="Pdfs">Where a free copy may be had, the likeliest first; empty when none is known.</param>
public sealed record LinkedWork(string Id, Metadata Metadata, IReadOnlyList<string> Pdfs, int CitedBy);

/// <param name="References">Most cited first: OpenAlex does not keep the order of the paper's own list.</param>
/// <param name="Related">As OpenAlex ranks them.</param>
public sealed record CitationNetwork(string WorkId, IReadOnlyList<LinkedWork> References, IReadOnlyList<LinkedWork> Related);

public abstract record CitationNetworkResult
{
    public sealed record Found(CitationNetwork Network) : CitationNetworkResult;
    public sealed record NotFound : CitationNetworkResult;
    public sealed record NetworkError : CitationNetworkResult;
}

/// <summary>What papers cite, through OpenAlex; the macOS CitationNetwork.swift, rule for rule.</summary>
public sealed partial class MetadataEngine
{
    /// <summary>How many works one request asks for (OpenAlex takes 100 at most; its free allowance counts requests).</summary>
    const int LinkedBatch = 100, DoiBatch = 50;
    const string LinkedFields = "id,doi,title,publication_year,publication_date,type,type_crossref,authorships,primary_location,biblio," +
                                "best_oa_location,locations,cited_by_count,abstract_inverted_index";

    // MARK: What a paper cites, and what is related to it (REF-06/07)

    public async Task<CitationNetworkResult> CitationNetwork(Metadata metadata, CancellationToken ct = default)
    {
        try
        {
            if (await OpenAlexWork(metadata, ct) is not { } work || ShortId(work) is not { } id) return new CitationNetworkResult.NotFound();
            List<string> cited = Ids(work, "referenced_works"), near = Ids(work, "related_works");
            var works = await WorksWithIds(cited.Concat(near), ct);
            var seen = new HashSet<string> { id };
            var references = cited.Where(seen.Add).Where(works.ContainsKey).Select(w => works[w])
                .OrderByDescending(w => w.CitedBy).ThenBy(w => w.Metadata.Title, StringComparer.Ordinal).ToList();
            var related = near.Where(seen.Add).Where(works.ContainsKey).Select(w => works[w]).ToList();
            return new CitationNetworkResult.Found(new(id, references, related));
        }
        catch (SourceException e) { return e.IsTransient || e.Kind == SourceErrorKind.Cancelled ? new CitationNetworkResult.NetworkError() : new CitationNetworkResult.NotFound(); }
    }

    /// <summary>Works by OpenAlex id, for a list picked from earlier (the browser extension's). Null when the network fails.</summary>
    public async Task<List<LinkedWork>?> LinkedWorks(IEnumerable<string> ids, CancellationToken ct = default)
    {
        var valid = ids.Where(id => WorkId().IsMatch(id)).ToList();
        try
        {
            var works = await WorksWithIds(valid, ct);
            return valid.Where(works.ContainsKey).Select(id => works[id]).ToList();
        }
        catch (SourceException) { return null; }
    }

    async Task<Dictionary<string, LinkedWork>> WorksWithIds(IEnumerable<string> ids, CancellationToken ct)
    {
        var works = new Dictionary<string, LinkedWork>();
        foreach (var batch in ids.Distinct().Order(StringComparer.Ordinal).Chunk(LinkedBatch))
            foreach (var work in await _openAlexLists.Works("openalex:" + string.Join('|', batch), LinkedFields, ct))
                if (LinkedWorkFrom(work) is { } linked) works[linked.Id] = linked;
        return works;
    }

    async Task<JsonElement?> OpenAlexWork(Metadata metadata, CancellationToken ct)
    {
        const string fields = "id,doi,title,publication_year,referenced_works,related_works";
        // The published version's list first; a preprint may be filed under it.
        string?[] dois = [FieldNormalizer.NormalizeDoi(metadata.Doi), Text.NonEmpty(metadata.ArxivId) is { } a ? "10.48550/arxiv." + a.ToLowerInvariant() : null];
        foreach (var doi in dois)
            if (doi != null && await _openAlexLists.Work(doi, fields, ct) is { } work) return work;
        var title = TitleNormalizer.Normalize(metadata.Title);
        if (title.Length <= 12) return null;
        foreach (var work in await _openAlexLists.Works($"title.search:{title}", fields, ct, 5))
            if (TitleNormalizer.Normalize(work.Str("title") ?? "") == title
                && (metadata.Year is not { } own || !int.TryParse(work.Str("publication_year"), out var year) || Math.Abs(own - year) <= 1)) return work;
        return null;
    }

    // MARK: Who cites whom among the library's papers (REF-09)

    /// <summary>What OpenAlex has on each paper that has a DOI or arXiv number, asked 50 at a time. A paper it does not have gets a
    /// record without a work, so that it is not asked for at every turn. Null when the network fails.</summary>
    public async Task<List<CitationRecord>?> CitationRecords(IEnumerable<Item> items, CancellationToken ct = default)
    {
        Dictionary<string, List<string>> byDoi = [], byArxiv = [], byTitle = [];
        static void Add(Dictionary<string, List<string>> lists, string key, string id) => (lists.TryGetValue(key, out var list) ? list : lists[key] = []).Add(id);
        foreach (var item in items)
        {
            var arxiv = Text.NonEmpty(item.ArxivId)?.ToLowerInvariant();
            if ((FieldNormalizer.NormalizeDoi(item.Doi) ?? (arxiv == null ? null : "10.48550/arxiv." + arxiv)) is not { } doi || doi.Contains('|') || doi.Contains(',')) continue;
            Add(byDoi, doi, item.Id);
            if (arxiv != null) Add(byArxiv, arxiv, item.Id);
            Add(byTitle, TitleNormalizer.Normalize(item.Title), item.Id);
        }
        var now = DateTime.UtcNow;
        var records = byDoi.Values.SelectMany(ids => ids).Distinct().ToDictionary(id => id, id => new CitationRecord(id, "", [], now));
        foreach (var batch in byDoi.Keys.Order(StringComparer.Ordinal).Chunk(DoiBatch))
        {
            List<JsonElement> works;
            try { works = await _openAlexLists.Works("doi:" + string.Join('|', batch), "id,doi,title,locations,referenced_works", ct); }
            catch (SourceException) { return null; }
            foreach (var work in works)
            {
                if (ShortId(work) is not { } id) continue;
                // A preprint asked for by its own DOI comes back as the published paper it became.
                var owners = new List<string>(FieldNormalizer.NormalizeDoi(work.Str("doi")) is { } doi ? byDoi.GetValueOrDefault(doi) ?? [] : []);
                foreach (var arxiv in ArxivIds(work)) owners.AddRange(byArxiv.GetValueOrDefault(arxiv.ToLowerInvariant()) ?? []);
                if (owners.Count == 0) owners = byTitle.GetValueOrDefault(TitleNormalizer.Normalize(work.Str("title") ?? "")) ?? [];
                foreach (var owner in owners.Where(o => records[o].WorkId.Length == 0)) records[owner] = new(owner, id, Ids(work, "referenced_works"), now);
            }
        }
        return [.. records.Values];
    }

    // MARK: Reading OpenAlex

    static string? ShortId(JsonElement work) => work.Str("id")?.Split('/').Last() is { } id && id.StartsWith('W') ? id : null;

    static List<string> Ids(JsonElement work, string field) => work.Get(field).Array().Select(e => ((JsonElement?)e).Str()?.Split('/').Last()).OfType<string>().ToList();

    static LinkedWork? LinkedWorkFrom(JsonElement work)
    {
        if (ShortId(work) is not { } id || OpenAlexClient.MetadataFrom(work) is not { } metadata) return null;
        // arXiv lets anyone download; publishers often turn a program away.
        var pdfs = ArxivIds(work).Take(1).Select(a => $"https://arxiv.org/pdf/{a}").ToList();
        var addresses = work.Get("locations").Array().Where(l => l.Str("is_oa") == "true").Select(l => l.Str("pdf_url")).Prepend(work.Get("best_oa_location")?.Str("pdf_url"));
        foreach (var address in addresses)
        {
            if (address == null || !Uri.TryCreate(address, UriKind.Absolute, out var url) || url.Scheme is not ("http" or "https") || pdfs.Contains(address)) continue;
            if (url.Host.EndsWith("arxiv.org", StringComparison.OrdinalIgnoreCase) && pdfs.Count > 0) continue;
            pdfs.Add(address);
        }
        return new(id, metadata, pdfs.Take(4).ToList(), int.TryParse(work.Str("cited_by_count"), out var count) ? count : 0);
    }

    /// <summary>The arXiv numbers it is kept under, without versions.</summary>
    static List<string> ArxivIds(JsonElement work)
    {
        var found = new List<string>();
        if (FieldNormalizer.NormalizeDoi(work.Str("doi")) is { } doi && IdentifierExtractor.ArxivIdFromDoi(doi) is { } own) found.Add(own);
        foreach (var location in work.Get("locations").Array())
        {
            if ((location.Str("landing_page_url") ?? location.Str("pdf_url")) is not { } page || ArxivPage().Match(page) is not { Success: true } match) continue;
            var id = ArxivSuffix().Replace(page[(match.Index + match.Length)..], "");
            if (id.Length > 0 && !found.Contains(id)) found.Add(id);
        }
        return found;
    }

    [GeneratedRegex(@"^W\d+$")] private static partial Regex WorkId();
    [GeneratedRegex(@"arxiv\.org/(abs|pdf)/")] private static partial Regex ArxivPage();
    [GeneratedRegex(@"(v\d+)?(\.pdf)?$")] private static partial Regex ArxivSuffix();
}
