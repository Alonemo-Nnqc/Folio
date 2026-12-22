import Foundation
import Testing

/// The list's columns, by the same cases as the Windows app's (shared/column-layout/cases.json).
@Suite struct ColumnFitTests {
    private struct Cases: Decodable {
        struct Column: Decodable { let id: String, minimum: Int, natural: Int, elastic: Bool }
        struct Fit: Decodable { let width: Int, gap: Int, choice: ColumnFit.Choice, shown: [String], widths: [Int] }
        struct Drag: Decodable { let room: Int, choice: ColumnFit.Choice, start: [Int], index: Int, by: Int, end: [Int], refit: [Int] }
        let columns: [Column], fits: [Fit], drags: [Drag]
    }

    private static func cases() throws -> (cases: Cases, columns: [ColumnFit.Column]) {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../shared/column-layout/cases.json").standardized
        let cases = try JSONDecoder().decode(Cases.self, from: Data(contentsOf: url))
        return (cases, cases.columns.map { .init(id: $0.id, minimum: $0.minimum, natural: $0.natural, elastic: $0.elastic) })
    }

    @Test func columnsFillTheListAtEveryWidth() throws {
        let (cases, columns) = try Self.cases()
        for fit in cases.fits {
            let shown = ColumnFit.shown(columns, width: fit.width, gap: fit.gap)
            #expect(shown.map(\.id) == fit.shown)
            #expect(ColumnFit.fit(shown, room: fit.width - fit.gap * shown.count, choice: fit.choice) == fit.widths)
        }
    }

    @Test func aColumnDraggedLeavesNoBlank() throws {
        let (cases, columns) = try Self.cases()
        for drag in cases.drags {
            let end = ColumnFit.resize(columns, from: drag.start, at: drag.index, by: drag.by)
            #expect(end == drag.end)
            #expect(end.reduce(0, +) == drag.room)
            let choice = ColumnFit.choice(after: end, from: drag.start, of: columns, room: drag.room, choice: drag.choice)
            #expect(ColumnFit.fit(columns, room: drag.room, choice: choice) == drag.refit)
        }
    }
}
