import CoreGraphics

/// The app's three corner radii (continuous curvature), so controls, cards and panels round alike.
/// Colour bars, capsules and miniature previews keep their own shapes.
enum Radius {
    /// Row highlights, chips, small buttons, fields.
    static let control: CGFloat = 6
    /// Cards, lists in popovers, option tiles.
    static let card: CGFloat = 10
    /// Panels, the message box, sheets drawn by the app.
    static let panel: CGFloat = 14
}
