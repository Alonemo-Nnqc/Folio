import Foundation
import Testing

/// Where 标记工具栏 goes when it is let go: the same cases as scripts/markup-place.test.mjs on Windows.
@Suite struct MarkupBarPlacementTests {
    private func near(_ x: CGFloat, _ y: CGFloat, _ left: CGFloat, now: MarkupBarPlacement? = nil, width: CGFloat = 1200) -> MarkupBarPlacement? {
        .near(CGPoint(x: x, y: y), barLeft: left, in: CGSize(width: width, height: 800), now: now)
    }

    @Test func nearASideItGoesThereAndAnywhereElseBack() {
        #expect(near(30, 400, 25) == .left)
        #expect(near(600, 30, 400) == .top)
        #expect(near(600, 400, 500) == nil)
        #expect(near(1190, 790, 900) == nil)
    }

    @Test func theLeftThirdIsNearTheLeft() {
        #expect(near(280, 400, 270) == .left)
        #expect(near(250, 300, 240, now: .top) == .left)
        #expect(near(320, 400, 310) == nil)
    }

    @Test func inTheCornerTheNearerSideWins() {
        #expect(near(40, 160, 30) == .left)
        #expect(near(200, 40, 190) == .top)
    }

    @Test func pushedAgainstTheLeftEdgeByItsMiddle() {
        #expect(near(420, 400, 10) == .left)
        #expect(near(420, 400, 60) == nil)
    }

    @Test func itDoesNotTurnBackAndForthOnTheLine() {
        // Between the two sides, and where a side's reach ends, it stays as it is.
        #expect(near(165, 100, 155, now: .left) == .left)
        #expect(near(165, 100, 155, now: .top) == .top)
        #expect(near(315, 400, 305, now: .left) == .left)
        #expect(near(315, 400, 305) == nil)
    }

    @Test func atRestInANarrowWindowItIsStillWhereItIs() {
        #expect(near(18, 30, 8, now: .top, width: 500) == .top)
        #expect(near(18, 90, 8, now: .top, width: 500) == .left)
        #expect(near(22, 180, 8, now: .left, width: 500) == .left)
    }

    @Test func aSpringStartsWhereItWasLetGoPassesItsRestOnceAndStops() {
        let spring = MarkupSpring.landing
        #expect(abs(spring.offset(from: 100, velocity: 300, after: 0) - 100) < 0.001)
        let path = stride(from: 0.0, through: 1.2, by: 1.0 / 120).map { spring.offset(from: 100, after: $0) }
        #expect(path.min()! < -4 && path.min()! > -15)
        #expect(abs(spring.offset(from: 100, after: spring.duration(from: 100))) < 0.5)
        #expect(spring.duration(from: 0) == 0)
    }
}
