import AppKit
import FolioCore

/// Columns of the item list (LIST-02). Raw values are persisted by NSTableView autosave.
enum ItemColumn: String, CaseIterable {
    case title, source, authors, year, tags, dateAdded, type, dateModified, doi, publisher
    case volume, issue, pages, readStatus, rating, fileCount, citationKey
    /// 分区 and 影响因子 from easyScholar (META-30).
    case journalRank, impactFactor
    /// 出版物: the venue's short name with its ranks as capsules.
    case venue

    var header: String {
        switch self {
        case .title: String(localized: "标题")
        case .source: String(localized: "来源")
        case .authors: String(localized: "作者")
        case .year: String(localized: "年份")
        case .tags: String(localized: "标签")
        case .dateAdded: String(localized: "添加日期")
        case .type: String(localized: "类型")
        case .dateModified: String(localized: "修改日期")
        case .doi: "DOI"
        case .publisher: String(localized: "出版社")
        case .volume: String(localized: "卷")
        case .issue: String(localized: "期")
        case .pages: String(localized: "页码")
        case .readStatus: String(localized: "阅读状态")
        case .rating: String(localized: "评分")
        case .fileCount: String(localized: "文件数")
        case .citationKey: String(localized: "引用键")
        case .journalRank: String(localized: "分区")
        case .impactFactor: String(localized: "影响因子")
        case .venue: String(localized: "出版物")
        }
    }

    var defaultWidth: CGFloat {
        switch self {
        case .title: 300
        case .source: 140
        case .authors: 150
        case .tags: 130
        case .year, .volume, .issue, .fileCount: 56
        case .readStatus: 64
        case .rating: 78
        case .dateAdded, .dateModified: 96
        case .doi, .citationKey, .publisher: 140
        case .type, .pages: 80
        case .journalRank: 76
        case .impactFactor: 70
        case .venue: 190
        }
    }

    /// Narrowest width that still shows typical content (dates must stay readable).
    var minimumWidth: CGFloat {
        switch self {
        case .title: 160
        case .dateAdded, .dateModified: 86
        case .year, .volume, .issue, .fileCount: 44
        case .rating: 76
        case .readStatus: 40
        case .tags: 70
        case .venue: 80
        default: 60
        }
    }

    /// Texts of any length: the column makes use of more room.
    var isElastic: Bool { [.title, .venue, .authors, .source, .tags, .publisher, .doi, .citationKey].contains(self) }

    var visibleByDefault: Bool {
        [.title, .venue, .authors, .year, .tags, .dateAdded].contains(self)
    }

    var sortColumn: SortColumn {
        switch self {
        case .title: .title
        case .source: .source
        case .authors: .authors
        case .year: .year
        case .tags: .tags
        case .dateAdded: .dateAdded
        case .type: .type
        case .dateModified: .dateModified
        case .doi: .doi
        case .publisher: .publisher
        case .volume: .volume
        case .issue: .issue
        case .pages: .pages
        case .readStatus: .readStatus
        case .rating: .rating
        case .fileCount: .fileCount
        case .citationKey: .citationKey
        case .journalRank: .journalRank
        case .impactFactor: .impactFactor
        case .venue: .venue
        }
    }

    var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }

    /// Dates as Finder lists them, short enough for a narrow column: "11月25日" this year, "2025/11/25" before it.
    static func listDate(_ date: Date) -> String {
        Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
            ? thisYearFormatter.string(from: date) : dateFormatter.string(from: date)
    }

    /// A date for the list, longest first: the cell shows the longest that fits its column ("11月25日", then "11/25").
    /// `samples` are the widest dates of each form (12月28日), so a column shows one form all the way down, not
    /// "10月7日" over "11/25".
    static func listDates(_ date: Date) -> (choices: [String], samples: [String]) {
        Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
            ? ([thisYearFormatter.string(from: date), shortFormatter.string(from: date)], thisYearSamples)
            : ([dateFormatter.string(from: date), shortYearFormatter.string(from: date)], earlierSamples)
    }

    private static let widest = Calendar.current.date(from: DateComponents(year: 2028, month: 12, day: 28)) ?? Date()
    private static let thisYearSamples = [thisYearFormatter.string(from: widest), shortFormatter.string(from: widest)]
    private static let earlierSamples = [dateFormatter.string(from: widest), shortYearFormatter.string(from: widest)]

    private static let shortFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("Md")
        return formatter
    }()

    private static let shortYearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("yyMd")
        return formatter
    }()

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/MM/dd"
        return formatter
    }()

    private static let thisYearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    /// Plain-text value for text columns; "—" when empty (LIST-05).
    func text(for item: Item, snapshot: LibrarySnapshot) -> String {
        let value: String? = switch self {
        case .title: item.title
        case .source: item.source
        case .authors: AuthorFormatter.listDisplay(item.authors)
        case .year: item.year.map(String.init)
        case .dateAdded: Self.listDate(item.dateAdded)
        case .dateModified: Self.listDate(item.dateModified)
        case .type: item.kind == .standalone ? nil : item.type.displayName
        case .doi: item.doi
        case .publisher: item.publisher
        case .volume: item.volume
        case .issue: item.issue
        case .pages: item.pages
        case .fileCount: String(snapshot.filesByItem[item.id]?.count ?? 0)
        case .citationKey: item.citationKey
        case .impactFactor: snapshot.journalMetrics(for: item)?.impactFactor.map(JournalMetrics.format)
        case .journalRank: snapshot.journalMetrics(for: item)?.rankText
        case .venue: VenueCatalog.venue(of: item)?.abbreviation
        case .readStatus, .rating, .tags: nil
        }
        guard let value, !value.trimmingCharacters(in: .whitespaces).isEmpty else { return "—" }
        return value
    }
}
