import Foundation

/// How the list's columns share its width: always all of it, in whole points. The Windows app's `columnFit.ts` is the same;
/// both run shared/column-layout/cases.json.
enum ColumnFit {
    struct Column: Equatable {
        let id: String
        let minimum: Int
        /// Its width until it is given another.
        let natural: Int
        /// Its texts are of any length (a venue, names): it makes use of more room. A year or a date does not.
        let elastic: Bool
        var isTitle: Bool { id == ColumnFit.title }
    }

    /// What was made of the widths by hand: of the other columns, and the title's share of the list at least.
    struct Choice: Codable, Equatable {
        var widths: [String: Double] = [:]
        var titleShare: Double?
    }

    static let title = "title"
    private static let titleShare = 0.45
    /// A title this wide can be told from the others: for less, a column is left out.
    private static let readableTitle = 220
    /// Which columns stay when there is no room for all, the first ones longest.
    private static let importance = ["venue", "authors", "year", "source", "tags", "readStatus", "rating", "impactFactor", "journalRank", "type",
                                     "pages", "volume", "issue", "publisher", "doi", "citationKey", "fileCount", "dateModified", "dateAdded"]

    private static func round(_ x: Double) -> Int { Int((x + 0.5).rounded(.down)) }

    /// `amount` in whole parts as the weights are to each other (smoothly: a little more amount is a little more of each).
    private static func portions(_ amount: Int, _ weights: [Int]) -> [Int] {
        let total = weights.reduce(0, +)
        guard total > 0 else { return weights.map { _ in 0 } }
        var seen = 0, given = 0
        return weights.map { weight in
            seen += weight
            let upTo = round(Double(amount * seen) / Double(total))
            defer { given = upTo }
            return upTo - given
        }
    }

    /// The least the title gets while the others can give way: what it was given, else enough to be read.
    private static func titleRoom(_ choice: Choice, _ room: Int) -> Double {
        choice.titleShare.map { $0 * Double(room) } ?? max(Double(readableTitle), titleShare * Double(room))
    }

    private static func wanted(_ column: Column, _ choice: Choice) -> Int {
        max(column.minimum, round(choice.widths[column.id] ?? Double(column.natural)))
    }

    /// The columns there is room for beside a title that can be read (`gap`: between two columns). The least important ones
    /// are left out while the list is this narrow, `pinned` (the one just asked for) last.
    static func shown(_ columns: [Column], width: Int, gap: Int, pinned: String? = nil) -> [Column] {
        var shown = columns
        func rank(_ column: Column) -> Int { column.id == pinned ? -1 : importance.firstIndex(of: column.id) ?? -1 }
        while shown.count > 1 {
            let room = width - gap * shown.count, others = shown.filter { !$0.isTitle }
            let title = shown.contains(where: \.isTitle) ? readableTitle : 0
            if others.map(\.minimum).reduce(0, +) + max(title, round(titleShare * Double(room))) <= room { break }
            var out = others[0]
            for column in others where rank(column) > rank(out) { out = column }
            shown.removeAll { $0 == out }
        }
        return shown
    }

    /// The widths in a list with `room` for them. The title has what the others leave, and at least its share: then the others
    /// give way in proportion to what they can, down to their minimum.
    static func fit(_ columns: [Column], room: Int, choice: Choice) -> [Int] {
        let others = columns.filter { !$0.isTitle }, title = columns.first(where: \.isTitle)
        let least = others.map(\.minimum).reduce(0, +), wants = others.map { wanted($0, choice) }, all = wants.reduce(0, +)
        let share = max(title?.minimum ?? 0, round(titleRoom(choice, room)))
        var forTitle = title == nil ? 0 : max(room - all, min(share, room - least))
        var widths: [Int]
        if title != nil, forTitle < 60 {
            // Narrower than every minimum together.
            forTitle = 60
            widths = portions(max(0, room - forTitle), others.map(\.minimum)).map { max(20, $0) }
        } else {
            widths = zip(wants, portions(all - (room - forTitle), zip(others, wants).map { $1 - $0.minimum })).map(-)
        }
        let rest = max(60, room - widths.reduce(0, +))
        return columns.map { $0.isTitle ? rest : widths.removeFirst() }
    }

    /// The right edge of a column moved by `by`, from the widths the drag began with. What it gains or loses is taken from, or
    /// goes to, the columns after it whose texts are of any length, so that the edge is under the pointer; where there is none
    /// (the last ones are a year, a date), the title's. No column is left with room it has no use for.
    static func resize(_ columns: [Column], from start: [Int], at index: Int, by: Int) -> [Int] {
        var widths = start
        let title = columns.firstIndex(where: \.isTitle)
        let after = Array(columns.indices.dropFirst(index + 1)), before = Array(columns.indices.prefix(index))
        func elastic(_ i: Int) -> Bool { columns[i].elastic }
        func spare(_ i: Int) -> Int { max(0, start[i] - columns[i].minimum) }
        if by > 0 {
            var left = by
            for group in [after.filter(elastic), before.filter { $0 == title }, before.filter { $0 != title && elastic($0) }, after.filter { !elastic($0) }] {
                let take = min(left, group.map(spare).reduce(0, +))
                for (i, part) in zip(group, portions(take, group.map(spare))) { widths[i] -= part }
                left -= take
            }
            widths[index] += by - left
        } else if by < 0 {
            var left = min(-by, spare(index))
            widths[index] -= left
            // First what they lack themselves.
            let lacks = after.map { max(0, columns[$0].natural - start[$0]) }
            let back = min(left, lacks.reduce(0, +))
            for (i, part) in zip(after, portions(back, lacks)) { widths[i] += part }
            left -= back
            let takers = after.contains(where: elastic) ? after.filter(elastic) : title.map { $0 < index } == true ? [title!] : after
            for (i, part) in zip(takers, portions(left, takers.map { columns[$0].natural })) { widths[i] += part }
        }
        return widths
    }

    /// What to keep of a drag from `start` to `end`: these widths in this list, and what they stand for in a wider or a
    /// narrower one.
    static func choice(after end: [Int], from start: [Int], of columns: [Column], room: Int, choice: Choice) -> Choice {
        var kept = choice
        let others = columns.indices.filter { !columns[$0].isTitle }
        // How far the others were squeezed.
        let full = others.map { wanted(columns[$0], choice) - columns[$0].minimum }.reduce(0, +)
        let had = others.map { start[$0] - columns[$0].minimum }.reduce(0, +)
        let squeeze = full > had && had > 0 ? Double(had) / Double(full) : 1
        for i in others where end[i] != start[i] {
            let column = columns[i], width = Double(end[i]), least = Double(column.minimum)
            kept.widths[column.id] = max(width, min(least + (width - least) / squeeze, Double(column.elastic ? column.natural * 2 : column.natural)))
        }
        if let title = columns.firstIndex(where: \.isTitle), end[title] != start[title],
           squeeze < 1 || Double(end[title]) < titleRoom(choice, room) {
            kept.titleShare = Double(end[title]) / Double(room)
        }
        return kept
    }

    /// Widths kept by an earlier version. It gave the last columns all the room others left, so a date's or a year's says little.
    static func choice(fromEarlier widths: [String: Double], of columns: [Column]) -> Choice {
        var kept = Choice()
        for column in columns where !column.isTitle && column.elastic {
            guard let width = widths[column.id], width > 0, round(width) != column.natural else { continue }
            kept.widths[column.id] = min(max(width, Double(column.minimum)), Double(column.natural * 2))
        }
        return kept
    }
}
