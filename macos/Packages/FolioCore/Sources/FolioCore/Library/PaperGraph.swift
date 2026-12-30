import Foundation

/// The library's papers and how they are linked, for the graph (REF-09). Encoded as the page that draws it reads it.
public struct PaperGraph: Codable, Sendable, Equatable {
    public struct Node: Codable, Sendable, Equatable {
        public var id: String
        public var title: String
        public var authors: String
        public var year: Int?
        public var venue: String
        public var groups: [String]
        /// 0 unread, 1 reading, 2 read.
        public var status: Int
        public var hasFile: Bool
    }

    public struct Edge: Codable, Sendable, Equatable {
        /// The paper that cites, for a reference.
        public var from: String
        public var to: String
        public var kind: RelationKind
        /// Found through OpenAlex rather than noted by the user.
        public var auto: Bool
    }

    public var nodes: [Node]
    public var edges: [Edge]

    public init(_ snapshot: LibrarySnapshot, records: [CitationRecord]) {
        let papers = snapshot.items.values.filter { !$0.isTrashed && snapshot.tracksReading($0) }
        let ids = Set(papers.map(\.id))
        nodes = papers.sorted { ($0.dateAdded, $0.id) < ($1.dateAdded, $1.id) }.map { item in
            Node(id: item.id, title: item.title, authors: AuthorFormatter.listDisplay(item.authors), year: item.year, venue: item.source ?? "",
                 groups: (snapshot.itemGroups[item.id] ?? []).sorted(), status: item.readStatus.rawValue, hasFile: !(snapshot.filesByItem[item.id] ?? []).isEmpty)
        }
        var found: [Edge] = []
        var cites: Set<[String]> = []
        for node in nodes {
            for other in snapshot.references[node.id] ?? [] where ids.contains(other) {
                cites.insert([node.id, other])
                found.append(Edge(from: node.id, to: other, kind: .reference, auto: false))
            }
            // Listed under both; one line.
            for other in snapshot.related[node.id] ?? [] where ids.contains(other) && node.id < other {
                found.append(Edge(from: node.id, to: other, kind: .related, auto: false))
            }
        }
        var byWork: [String: [String]] = [:]
        for record in records where !record.workId.isEmpty && ids.contains(record.itemId) { byWork[record.workId, default: []].append(record.itemId) }
        for record in records.sorted(by: { $0.itemId < $1.itemId }) where ids.contains(record.itemId) {
            for work in record.citedIds {
                for other in byWork[work] ?? [] where other != record.itemId && cites.insert([record.itemId, other]).inserted {
                    found.append(Edge(from: record.itemId, to: other, kind: .reference, auto: true))
                }
            }
        }
        edges = found
    }
}
