import FolioCore
import Foundation

/// A work cited by a paper, or related to it (REF-06).
public struct LinkedWork: Sendable, Equatable, Identifiable {
    /// OpenAlex's id, e.g. "W2194775991".
    public var id: String
    public var metadata: Metadata
    /// Where a free copy may be had, the likeliest first; empty when none is known.
    public var pdfs: [URL]
    public var citedBy: Int

    public init(id: String, metadata: Metadata, pdfs: [URL] = [], citedBy: Int = 0) {
        self.id = id
        self.metadata = metadata
        self.pdfs = pdfs
        self.citedBy = citedBy
    }
}

public struct CitationNetwork: Sendable, Equatable {
    public var workId: String
    /// Most cited first: OpenAlex does not keep the order of the paper's own list.
    public var references: [LinkedWork]
    /// As OpenAlex ranks them.
    public var related: [LinkedWork]
}

public enum CitationNetworkResult: Sendable, Equatable {
    case found(CitationNetwork)
    case notFound
    case networkError
}

extension MetadataEngine {
    /// How many works one request asks for (OpenAlex takes 100 at most; its free allowance counts requests).
    static let linkedBatch = 100
    static let doiBatch = 50

    // MARK: What a paper cites, and what is related to it (REF-06/07)

    public func citationNetwork(of metadata: Metadata) async -> CitationNetworkResult {
        do {
            guard let work = try await openAlexWork(for: metadata), let id = work.shortId else { return .notFound }
            let cited = (work.referencedWorks ?? []).map(OpenAlexClient.shortId), near = (work.relatedWorks ?? []).map(OpenAlexClient.shortId)
            let works = try await works(withIds: Array(Set(cited + near)).sorted())
            var seen: Set<String> = [id]
            let references = cited.compactMap { seen.insert($0).inserted ? works[$0] : nil }
                .sorted { ($0.citedBy, $1.metadata.title) > ($1.citedBy, $0.metadata.title) }
            let related = near.compactMap { seen.insert($0).inserted ? works[$0] : nil }
            return .found(CitationNetwork(workId: id, references: references, related: related))
        } catch {
            return error.isTransient ? .networkError : .notFound
        }
    }

    /// Works by OpenAlex id, for a list picked from earlier (the browser extension's). Nil when the network fails.
    public func linkedWorks(ids: [String]) async -> [LinkedWork]? {
        let valid = ids.filter { $0.wholeMatch(of: /W\d+/) != nil }
        guard let works = try? await works(withIds: Array(Set(valid)).sorted()) else { return nil }
        return valid.compactMap { works[$0] }
    }

    private func works(withIds ids: [String]) async throws(SourceError) -> [String: LinkedWork] {
        var works: [String: LinkedWork] = [:]
        for start in stride(from: 0, to: ids.count, by: Self.linkedBatch) {
            let batch = ids[start..<min(start + Self.linkedBatch, ids.count)]
            for work in try await openAlexLists.works(filter: "openalex:" + batch.joined(separator: "|"), select: OpenAlexClient.linkedFields) {
                if let linked = OpenAlexClient.linkedWork(from: work) { works[linked.id] = linked }
            }
        }
        return works
    }

    private func openAlexWork(for metadata: Metadata) async throws(SourceError) -> OpenAlexClient.Work? {
        let fields = "id,doi,title,publication_year,referenced_works,related_works"
        // The published version's list first; a preprint may be filed under it.
        for doi in [FieldNormalizer.normalizeDOI(metadata.doi), FieldNormalizer.nonEmpty(metadata.arxivId).map { "10.48550/arxiv." + $0.lowercased() }] {
            if let doi, let work = try await openAlexLists.work(doi: doi, select: fields) { return work }
        }
        let title = TitleNormalizer.normalize(metadata.title)
        guard title.count > 12 else { return nil }
        return try await openAlexLists.works(filter: "title.search:\(title)", select: fields, perPage: 5).first {
            TitleNormalizer.normalize($0.title ?? "") == title
                && (metadata.year == nil || $0.publicationYear == nil || abs(metadata.year! - $0.publicationYear!) <= 1)
        }
    }

    // MARK: Who cites whom among the library's papers (REF-09)

    /// What OpenAlex has on each paper that has a DOI or arXiv number, asked 50 at a time. A paper it does not have gets a
    /// record without a work, so that it is not asked for at every turn. Nil when the network fails.
    public func citationRecords(for items: [Item]) async -> [CitationRecord]? {
        var byDOI: [String: [String]] = [:], byArxiv: [String: [String]] = [:], byTitle: [String: [String]] = [:]
        var asked: [String] = []
        for item in items {
            let own = FieldNormalizer.normalizeDOI(item.doi), arxiv = FieldNormalizer.nonEmpty(item.arxivId)?.lowercased()
            guard let doi = own ?? arxiv.map({ "10.48550/arxiv." + $0 }), !doi.contains(where: { "|,".contains($0) }) else { continue }
            byDOI[doi, default: []].append(item.id)
            if let arxiv { byArxiv[arxiv, default: []].append(item.id) }
            byTitle[TitleNormalizer.normalize(item.title), default: []].append(item.id)
            asked.append(doi)
        }
        let dois = Array(Set(asked)).sorted()
        var records = Dictionary(uniqueKeysWithValues: Set(byDOI.values.joined()).map { ($0, CitationRecord(itemId: $0, workId: "", cited: [])) })
        for start in stride(from: 0, to: dois.count, by: Self.doiBatch) {
            let batch = dois[start..<min(start + Self.doiBatch, dois.count)]
            guard let works = try? await openAlexLists.works(filter: "doi:" + batch.joined(separator: "|"),
                                                        select: "id,doi,title,locations,referenced_works") else { return nil }
            for work in works {
                guard let id = work.shortId else { continue }
                // A preprint asked for by its own DOI comes back as the published paper it became.
                var owners = FieldNormalizer.normalizeDOI(work.doi).flatMap { byDOI[$0] } ?? []
                for arxiv in work.arxivIds { owners += byArxiv[arxiv.lowercased()] ?? [] }
                if owners.isEmpty { owners = byTitle[TitleNormalizer.normalize(work.title ?? "")] ?? [] }
                for owner in owners where records[owner]?.workId.isEmpty == true {
                    records[owner] = CitationRecord(itemId: owner, workId: id, cited: (work.referencedWorks ?? []).map(OpenAlexClient.shortId))
                }
            }
        }
        return Array(records.values)
    }
}

extension OpenAlexClient {
    static let linkedFields = "id,doi,title,publication_year,publication_date,type,type_crossref,authorships,primary_location,biblio,"
        + "best_oa_location,locations,cited_by_count,abstract_inverted_index"

    static func shortId(_ id: String) -> String { id.split(separator: "/").last.map(String.init) ?? id }

    func work(doi: String, select: String) async throws(SourceError) -> Work? {
        guard let path = doi.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL.make("https://api.openalex.org/works/doi:\(path)", query: [("select", select), ("mailto", mailto), ("api_key", apiKey)]) else { return nil }
        return try await transport.getJSON(Work.self, from: url)
    }

    func works(filter: String, select: String, perPage: Int = 100) async throws(SourceError) -> [Work] {
        guard let url = URL.make("https://api.openalex.org/works", query: [
            ("filter", filter), ("per-page", String(perPage)), ("select", select), ("mailto", mailto), ("api_key", apiKey),
        ]) else { return [] }
        return try await transport.getJSON(Response.self, from: url)?.results ?? []
    }

    static func linkedWork(from work: Work) -> LinkedWork? {
        guard let id = work.shortId, let metadata = metadata(from: work) else { return nil }
        // arXiv lets anyone download; publishers often turn a program away.
        var pdfs = work.arxivIds.prefix(1).compactMap { URL(string: "https://arxiv.org/pdf/\($0)") }
        for address in [work.bestOALocation?.pdfURL] + (work.locations ?? []).filter({ $0.isOA == true }).map(\.pdfURL) {
            guard let address, let url = URL(string: address), ["http", "https"].contains(url.scheme), !pdfs.contains(url),
                  !(url.host()?.hasSuffix("arxiv.org") == true && !pdfs.isEmpty) else { continue }
            pdfs.append(url)
        }
        return LinkedWork(id: id, metadata: metadata, pdfs: Array(pdfs.prefix(4)), citedBy: work.citedByCount ?? 0)
    }
}

extension OpenAlexClient.Work {
    var shortId: String? { id.map(OpenAlexClient.shortId).flatMap { $0.hasPrefix("W") ? $0 : nil } }

    /// The arXiv numbers it is kept under, without versions.
    var arxivIds: [String] {
        var found: [String] = []
        if let doi = FieldNormalizer.normalizeDOI(doi), let own = IdentifierExtractor.arxivID(fromDOI: doi) { found.append(own) }
        for location in locations ?? [] {
            guard let page = location.landingPageURL ?? location.pdfURL, let range = page.range(of: #"arxiv\.org/(abs|pdf)/"#, options: .regularExpression) else { continue }
            let id = page[range.upperBound...].replacingOccurrences(of: #"(v\d+)?(\.pdf)?$"#, with: "", options: .regularExpression)
            if !id.isEmpty, !found.contains(id) { found.append(id) }
        }
        return found
    }
}
