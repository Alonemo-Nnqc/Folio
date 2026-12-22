import AppKit
import SwiftUI

/// The colours of the settings. In the dark: neutral greys, the cards one flat step lighter than the ground, no rims or
/// shadows; the only lines are the hairlines between rows. In the light: white cards on a cool paper grey.
enum SettingsPalette {
    static let canvas = color(light: 0xF5F5F7, dark: 0x353535)
    /// A sheet stands over the window.
    static let sheet = color(light: 0xF5F5F7, dark: 0x303030)
    /// A sheet that is one page to write on.
    static let page = color(light: 0xFFFFFF, dark: 0x353535)
    static let sidebar = color(light: 0xECECF0, dark: 0x272727)
    static let card = color(light: 0xFFFFFF, dark: 0x3F3F3F)
    /// The cards' edge: only in the light, where white on pale grey needs one.
    static let rim = color(light: 0x000000, 0.07, dark: 0x000000, 0)
    static let line = color(light: 0x000000, 0.07, dark: 0xFFFFFF, 0.09)
    static let shadow = color(light: 0x000000, 0.04, dark: 0x000000, 0)
    /// A section's name over its card: quieter than the rows.
    static let header = color(light: 0x000000, 0.5, dark: 0xFFFFFF, 0.4)
    /// What is written in: let into the card.
    static let well = color(light: 0x000000, 0.035, dark: 0x000000, 0.2)
    static let wellEdge = color(light: 0x000000, 0.1, dark: 0xFFFFFF, 0.06)
    /// Between the sidebar and the page.
    static let seam = color(light: 0x000000, 0.09, dark: 0x000000, 0.4)
    static let selection = color(light: 0x000000, 0.075, dark: 0xFFFFFF, 0.13)

    private static func color(light: Int, _ lightAlpha: Double = 1, dark: Int, _ darkAlpha: Double = 1) -> Color {
        func make(_ rgb: Int, _ alpha: Double) -> NSColor {
            NSColor(srgbRed: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255, alpha: alpha)
        }
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? make(dark, darkAlpha) : make(light, lightAlpha) })
    }
}

/// A card: one flat fill (and a hairline edge in the light).
struct SettingsCard: View {
    var radius: CGFloat = 12

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(SettingsPalette.card)
            .shadow(color: SettingsPalette.shadow, radius: 3, y: 1)
            .overlay(shape.strokeBorder(SettingsPalette.rim))
    }
}

extension View {
    /// A form of settings: its sections are cards on the settings' own ground.
    @ViewBuilder func settingsForm() -> some View {
        if #available(macOS 15, *) {
            formStyle(SettingsFormStyle())
        } else {
            formStyle(.grouped).scrollContentBackground(.hidden)
        }
    }

    /// The ground under a sheet of settings.
    func settingsSheet() -> some View {
        background { SheetGround() }.background { SettingsPalette.sheet.ignoresSafeArea() }
    }

    /// A row that fills its card to the edges.
    @ViewBuilder func fillsSettingsCard() -> some View {
        if #available(macOS 15, *) { containerValue(\.fillsSettingsCard, true) } else { listRowInsets(EdgeInsets()) }
    }

    /// A choice as wide as what is chosen (the system's is as wide as the longest thing that could be), on a plate like
    /// the buttons'.
    func settingsPicker() -> some View { buttonStyle(.borderless).environment(\.isSettingsPicker, true) }

    /// A field to write in, in a sheet or a popover: as wide as there is room.
    func sheetField() -> some View { modifier(SettingsFieldStyle(width: nil)) }

    /// A field to write in, at the end of a row.
    func settingsField(width: CGFloat = 260) -> some View { modifier(SettingsFieldStyle(width: width)) }
}

private struct IsSettingsPicker: EnvironmentKey { static let defaultValue = false }
private extension EnvironmentValues {
    var isSettingsPicker: Bool {
        get { self[IsSettingsPicker.self] }
        set { self[IsSettingsPicker.self] = newValue }
    }
}

@available(macOS 15, *)
extension ContainerValues {
    @Entry var fillsSettingsCard = false
}

/// The grouped form drawn by Folio: the system's has no say in the colour of its cards. (macOS 14 cannot take a form's
/// sections apart; there the system's stays, on the same ground.)
@available(macOS 15, *)
struct SettingsFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Group(sections: configuration.content) { sections in
                    ForEach(sections) { SettingsFormSection(section: $0) }
                }
            }
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 28)
        }
        .labeledContentStyle(SettingsRowStyle())
    }
}

@available(macOS 15, *)
private struct SettingsFormSection: View {
    let section: SectionConfiguration

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !section.header.isEmpty {
                section.header.font(.system(size: 13)).foregroundStyle(SettingsPalette.header).padding(.horizontal, 16)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) {
                ForEach(section.content) { row in
                    let fills = row.containerValues.fillsSettingsCard
                    if row.id != section.content.first?.id {
                        SettingsPalette.line.frame(height: 1).padding(.horizontal, 16)
                    }
                    row.frame(maxWidth: .infinity, minHeight: fills ? nil : 24, alignment: .leading)
                        .padding(.horizontal, fills ? 0 : 16).padding(.vertical, fills ? 0 : 11)
                }
            }
            .background(SettingsCard())
            if !section.footer.isEmpty {
                section.footer.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 16)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The name on the left, the control on the right, on one middle line.
private struct SettingsRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: LabeledContentStyleConfiguration
        @Environment(\.isSettingsPicker) private var isPicker

        var body: some View {
            HStack(alignment: .center, spacing: 16) {
                // A long choice is shortened rather than the label squeezed into a column of single words.
                configuration.label.frame(minWidth: isPicker ? 170 : nil, maxWidth: .infinity, alignment: .leading)
                if isPicker {
                    // Only the choice and its arrows, as in System Settings: no plate.
                    configuration.content.frame(height: 24).layoutPriority(1)
                } else {
                    configuration.content.multilineTextAlignment(.trailing).layoutPriority(1)
                }
            }
        }
    }
}

private struct SettingsFieldStyle: ViewModifier {
    let width: CGFloat?
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        content.labelsHidden().textFieldStyle(.plain).multilineTextAlignment(.leading).focused($focused)
            .padding(.horizontal, 8).frame(width: width, height: 26)
            .background(shape.fill(SettingsPalette.well))
            .overlay(shape.strokeBorder(focused ? Color.accentColor.opacity(0.8) : SettingsPalette.wellEdge, lineWidth: focused ? 1.5 : 1))
    }
}

/// A state in a few words after a small dot; only the dot has a colour.
struct StatusDot: View {
    enum Tone { case positive, attention, neutral, info }
    let text: String
    let tone: Tone

    private var color: Color {
        switch tone {
        case .positive: .green
        case .attention: .orange
        case .neutral: .secondary.opacity(0.6)
        case .info: .blue
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
