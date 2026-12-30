import FolioCore
import FolioMetadata
import Foundation

enum RetrievalResult: Sendable, Equatable {
    case found(Metadata)
    case notFound
    case networkError
}

/// The slice of the metadata engine the app depends on; lets the UI run before the engine is wired in.
protocol MetadataResolving: Sendable {
    func resolvePDF(at url: URL) async -> RetrievalResult
    func resolve(identifier: String) async -> RetrievalResult
    func search(_ query: String) async -> [Metadata]
    /// What a paper cites, and what is related to it (REF-06).
    func citationNetwork(of metadata: Metadata) async -> CitationNetworkResult
    /// Works of such a list, by OpenAlex id; nil when the network fails.
    func linkedWorks(ids: [String]) async -> [LinkedWork]?
    /// Who cites whom among papers of the library (REF-09); nil when the network fails.
    func citationRecords(for items: [Item]) async -> [CitationRecord]?
}

struct UnavailableResolver: MetadataResolving {
    func resolvePDF(at url: URL) async -> RetrievalResult { .notFound }
    func resolve(identifier: String) async -> RetrievalResult { .notFound }
    func search(_ query: String) async -> [Metadata] { [] }
    func citationNetwork(of metadata: Metadata) async -> CitationNetworkResult { .notFound }
    func linkedWorks(ids: [String]) async -> [LinkedWork]? { [] }
    func citationRecords(for items: [Item]) async -> [CitationRecord]? { [] }
}
