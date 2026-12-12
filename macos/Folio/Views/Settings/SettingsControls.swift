import Observation
import SwiftUI

/// "重新检测" in a settings section header: the circular-arrows symbol turns while the check runs, then the
/// result ("找到 3 个智能体") shows beside the button for a few seconds, so a click always visibly does something.
struct RedetectButton: View {
    let isChecking: Bool
    let result: String?
    var help = String(localized: "重新检测")
    let action: () -> Void

    /// The arrow-head variant is new in macOS 15.
    private static var symbol: String {
        if #available(macOS 15, *) { "arrow.trianglehead.2.clockwise.rotate.90" } else { "arrow.clockwise" }
    }

    var body: some View {
        HStack(spacing: 8) {
            if let result {
                Label(result, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .symbolRenderingMode(.hierarchical)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
            }
            Button(action: action) {
                Label(isChecking ? String(localized: "正在检测…") : String(localized: "重新检测"), systemImage: Self.symbol)
                    .spinning(isChecking)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isChecking)
            .help(help)
        }
        .animation(.smooth(duration: 0.25), value: result)
        .animation(.smooth(duration: 0.25), value: isChecking)
    }
}

/// Drives a `RedetectButton`: runs the check for at least a moment (an instant check reads as "nothing
/// happened"), then shows its one-line result for three seconds.
@Observable
final class RedetectState {
    private(set) var isChecking = false
    private(set) var result: String?
    private var generation = 0

    func run(_ check: @escaping () async -> String) {
        guard !isChecking else { return }
        isChecking = true
        result = nil
        Task {
            let started = ContinuousClock.now
            let text = await check()
            try? await Task.sleep(until: started + .milliseconds(600))
            isChecking = false
            result = text
            generation += 1
            let current = generation
            try? await Task.sleep(for: .seconds(3))
            if current == generation { result = nil }
        }
    }
}

/// A coloured status pill ("● 已启用"), readable at a glance unlike a line of grey caption text.
struct StatusBadge: View {
    enum Tone { case positive, attention, neutral, info }
    let text: String
    let tone: Tone

    private var color: Color {
        switch tone {
        case .positive: .green
        case .attention: .orange
        case .neutral: .secondary
        case .info: .blue
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.callout.weight(.medium))
        }
        .foregroundStyle(tone == .neutral ? Color.secondary : color)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(color.opacity(0.13), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.28), lineWidth: 0.5))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A settings row's label of more than one line: the switch, pop-up or buttons beside it are centred on it.
/// (The grouped form sets them on the label's first baseline, which leaves them high beside two lines.)
struct RowLabel<Content: View>: View {
    var spacing: CGFloat = 2
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }.centersRowControl()
    }
}

extension View {
    /// See `RowLabel`: the label's first baseline moved to its middle (a control's text sits about 4 points below
    /// its own middle), so the form's baseline alignment centres the control on the label.
    func centersRowControl() -> some View {
        alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
    }
}

private extension View {
    /// The circular arrows turn while a check runs (pulse before macOS 15, which has no rotate effect).
    @ViewBuilder func spinning(_ active: Bool) -> some View {
        if #available(macOS 15, *) {
            symbolEffect(.rotate, options: .repeat(.continuous), isActive: active)
        } else {
            symbolEffect(.pulse, options: .repeating, isActive: active)
        }
    }
}

/// A settings row's control centred on its label, however many lines the label runs to. (The grouped form sets a
/// switch, a pop-up or a button level with the label's first line, which leaves it high beside a two-line label.)
struct SettingsToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: ToggleStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            HStack(alignment: .center, spacing: 16) {
                configuration.label
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(isEnabled ? 1 : 0.45)
                    .accessibilityHidden(true)
                Toggle(isOn: configuration.$isOn) { configuration.label }
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
        }
    }
}
