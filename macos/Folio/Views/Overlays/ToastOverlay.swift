import SwiftUI

/// Bottom-centred glass capsule for short notices (UI-04). It rises from the window's bottom edge and, when it goes,
/// sinks back below it.
struct ToastOverlay: View {
    let center: ToastCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The toast on screen: kept while it sinks away after the centre has let it go. The view is as tall as what it
    /// shows (its host sizes to it), so a toast taken out at once left nothing to animate and simply vanished.
    @State private var shown: ToastCenter.Toast?
    @State private var leaving = false

    /// Far enough down that a two-line capsule is below the window's edge (the capsule sits 24 pt above it).
    private static let sink: CGFloat = 120

    var body: some View {
        ZStack {
            if let toast = shown {
                HStack(spacing: 12) {
                    Label(toast.message, systemImage: toast.systemImage)
                        .lineLimit(2)
                    if let title = toast.actionTitle, let action = toast.action {
                        Button(title) {
                            center.dismiss()
                            action()
                        }
                        .glassProminentButtonStyle()
                        .controlSize(.small)
                    }
                }
                    .font(.callout)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassBackground(in: Capsule())
                    .onTapGesture { center.dismiss() }
                    .offset(y: leaving && !reduceMotion ? Self.sink : 0)
                    .opacity(leaving ? 0 : 1)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    .id(toast.id)
                    .accessibilityIdentifier("toast")
                    .allowsHitTesting(!leaving)
            }
        }
        .padding(.bottom, 24)
        .onChange(of: center.current, initial: true) { _, toast in follow(toast) }
    }

    private func follow(_ toast: ToastCenter.Toast?) {
        if let toast {
            guard toast != shown || leaving else { return }
            leaving = false
            withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.2)) { shown = toast }
        } else if shown != nil, !leaving {
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .easeIn(duration: 0.28)) {
                leaving = true
            } completion: {
                // Unless another toast came meanwhile.
                guard center.current == nil, leaving else { return }
                shown = nil
                leaving = false
            }
        }
    }
}
