import Foundation

/// Where 标记工具栏 lies over the pages.
enum MarkupBarPlacement: String, CaseIterable, Identifiable {
    case top, left
    var id: String { rawValue }
    var title: String { self == .top ? String(localized: "上方") : String(localized: "左侧") }

    /// Where the bar goes when it is let go with the pointer at `point` (from the top left corner of the pages' area):
    /// the side it is near, or nil, back to where it was. The left third of the pages is near the left.
    /// `barLeft`: how far the bar's own left end is from the left edge, lying as it was when it was taken hold of — pushed
    /// against the edge, the bar is at that side wherever it is held. `now`: the side it would go to so far; it keeps to it
    /// until another is clearly nearer, so that it does not turn back and forth on the line between them.
    static func near(_ point: CGPoint, barLeft: CGFloat, in size: CGSize, now: MarkupBarPlacement?) -> MarkupBarPlacement? {
        // At rest the bar is held about 30 points from its side: that much is no distance.
        let fromLeft = max(0, point.x - 30) / max(60, min(300, size.width * 0.34) - 30)
        let fromTop = max(0, point.y - 30) / max(60, min(170, size.height * 0.28) - 30)
        if barLeft < 24, now != .top || fromTop > 0.35 || barLeft < -12 { return .left }
        let reach: (MarkupBarPlacement) -> CGFloat = { $0 == now ? 1.12 : 1 }
        let left = fromLeft <= reach(.left) ? fromLeft : nil, top = fromTop <= reach(.top) ? fromTop : nil
        guard let left else { return top == nil ? nil : .top }
        guard let top else { return .left }
        if let now, abs(left - top) < 0.15 { return now }
        return left < top ? .left : .top
    }
}

/// How large the tools on 标记工具栏 are.
enum MarkupBarSize: String, CaseIterable, Identifiable {
    case small, regular, large
    var id: String { rawValue }
    /// A button's side; the bar is 10 points thicker.
    var side: CGFloat { self == .small ? 28 : self == .regular ? 34 : 40 }
    var title: String {
        switch self {
        case .small: String(localized: "小")
        case .regular: String(localized: "标准")
        case .large: String(localized: "大")
        }
    }
}

/// What the chosen tool's circle is filled with.
enum MarkupBarHighlight: String, CaseIterable, Identifiable {
    case ink, accent, tool
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ink: String(localized: "墨色")
        case .accent: String(localized: "系统强调色")
        case .tool: String(localized: "跟随工具颜色")
        }
    }
}

/// A spring let go of: how far it still is from its rest after `time`, a little past it once on the way. The same curve as
/// `springOffset` on Windows.
struct MarkupSpring {
    /// How long one swing takes, and how soon it dies down (1: no swing at all).
    var response: Double, damping: Double
    static let landing = MarkupSpring(response: 0.42, damping: 0.62)
    static let arriving = MarkupSpring(response: 0.46, damping: 0.72)
    static let turning = MarkupSpring(response: 0.34, damping: 0.86)

    func offset(from start: Double, velocity: Double = 0, after time: Double) -> Double {
        let frequency = 2 * Double.pi / response, swing = frequency * (1 - damping * damping).squareRoot()
        let side = (velocity + damping * frequency * start) / swing
        return exp(-damping * frequency * time) * (start * cos(swing * time) + side * sin(swing * time))
    }

    /// When nothing of it can be seen any more.
    func duration(from start: Double, velocity: Double = 0) -> Double {
        let frequency = 2 * Double.pi / response
        let most = abs(start) + abs(velocity) / frequency
        return most < 0.25 ? 0 : min(1.4, log(most / 0.25) / (damping * frequency))
    }
}
