import SwiftUI

/// The app's button fills: one flat colour, no glass, gloss or shadow. A capsule, as the system's own push buttons
/// are, sized by the control size. `.flatProminent` is the accent-coloured button that does the page's main thing;
/// `.flat` is a quiet grey one beside it.
struct FlatButtonStyle: ButtonStyle {
    var prominent = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineLimit(1)
            .padding(.horizontal, padding.width)
            .padding(.vertical, padding.height)
            .frame(minWidth: minWidth)
            .foregroundStyle(foreground)
            .background(fill(pressed: configuration.isPressed), in: Capsule())
            .contentShape(Capsule())
    }

    private var padding: CGSize {
        switch controlSize {
        case .mini: CGSize(width: 8, height: 2)
        case .small: CGSize(width: 10, height: 3)
        case .large, .extraLarge: CGSize(width: 16, height: 7)
        default: CGSize(width: 12, height: 4)
        }
    }

    /// Short labels (好, 完成) still read as buttons.
    private var minWidth: CGFloat? {
        switch controlSize {
        case .mini, .small: nil
        case .large, .extraLarge: 64
        default: 52
        }
    }

    private var foreground: Color {
        guard isEnabled else { return Color(nsColor: .tertiaryLabelColor) }
        return prominent ? .white : .primary
    }

    private func fill(pressed: Bool) -> Color {
        guard isEnabled else { return Color.primary.opacity(0.06) }
        if prominent {
            return pressed ? Color(nsColor: NSColor.controlAccentColor.shadow(withLevel: 0.18) ?? .controlAccentColor) : .accentColor
        }
        return Color.primary.opacity(pressed ? 0.14 : 0.08)
    }
}

extension ButtonStyle where Self == FlatButtonStyle {
    /// The page's main action, in the accent colour.
    static var flatProminent: FlatButtonStyle { FlatButtonStyle(prominent: true) }
    /// A quiet grey button.
    static var flat: FlatButtonStyle { FlatButtonStyle() }
}
