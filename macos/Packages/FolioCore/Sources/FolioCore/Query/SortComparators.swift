import Foundation

/// Column sorting for the item list. Empty values always sort last, whatever the direction.
enum SortComparators {
    enum Key {
        case text(String?)
        case number(Double?)

        var isEmpty: Bool {
            switch self {
            case .text(let s): (s?.trimmingCharacters(in: .whitespaces) ?? "").isEmpty
            case .number(let n): n == nil
            }
        }
    }

    static func sorted(_ items: [Item], by column: SortColumn, ascending: Bool, snapshot: LibrarySnapshot) -> [Item] {
        // What each is sorted by, found out once: a venue takes many comparisons with the names it knows.
        let keyed = items.map { item in
            let key = key(column, item: item, snapshot: snapshot)
            return (item: item, key: key, isEmpty: key.isEmpty)
        }
        return keyed.sorted { a, b in
            if a.isEmpty != b.isEmpty { return b.isEmpty }
            if !a.isEmpty {
                let result = compare(a.key, b.key)
                if result != .orderedSame { return ascending ? result == .orderedAscending : result == .orderedDescending }
            }
            let tie = a.item.title.localizedStandardCompare(b.item.title)
            return tie == .orderedSame ? a.item.id < b.item.id : tie == .orderedAscending
        }.map(\.item)
    }

    private static func key(_ column: SortColumn, item: Item, snapshot: LibrarySnapshot) -> Key {
        switch column {
        case .title: .text(item.title)
        case .authors: .text(AuthorFormatter.listDisplay(item.authors))
        case .year: .number(item.year.map(Double.init))
        case .source: .text(item.source)
        case .type: .text(item.kind == .standalone ? nil : item.type.displayName)
        case .dateAdded: .number(item.dateAdded.timeIntervalSince1970)
        case .dateModified: .number(item.dateModified.timeIntervalSince1970)
        case .doi: .text(item.doi)
        case .publisher: .text(item.publisher)
        case .volume: .text(item.volume)
        case .issue: .text(item.issue)
        case .pages: .text(item.pages)
        case .readStatus: .number(item.kind == .standalone ? nil : Double(item.readStatus.rawValue))
        case .rating: .number(item.rating > 0 ? Double(item.rating) : nil)
        case .fileCount: .number(Double(snapshot.filesByItem[item.id]?.count ?? 0))
        case .citationKey: .text(item.citationKey)
        case .tags: .text(snapshot.tags(of: item.id).first?.name)
        case .journalRank: .number(snapshot.journalMetrics(for: item)?.rankSortKey)
        case .impactFactor: .number(snapshot.journalMetrics(for: item)?.impactFactor)
        case .venue: .text(VenueCatalog.venue(of: item)?.abbreviation)
        }
    }

    private static func compare(_ a: Key, _ b: Key) -> ComparisonResult {
        switch (a, b) {
        case let (.text(x?), .text(y?)):
            return x.localizedStandardCompare(y)
        case let (.number(x?), .number(y?)):
            return x < y ? .orderedAscending : (x > y ? .orderedDescending : .orderedSame)
        default:
            return .orderedSame
        }
    }
}
