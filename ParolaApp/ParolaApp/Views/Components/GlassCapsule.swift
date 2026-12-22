import SwiftUI

/// A Liquid Glass capsule of an exact height, clear or filled; the filled one carries its own ink.
struct GlassCapsuleButtonStyle: ButtonStyle {
    enum Prominence {
        case standard
        case secondary
        /// A solid fill and the ink set on it: white on red, `onAccent` on the accent.
        case tinted(Color, ink: Color = .white)
    }

    var prominence: Prominence = .standard
    var height: CGFloat
    var horizontalPadding: CGFloat = DS.Spacing.medium
    var minWidth: CGFloat?

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, style: self)
    }

    /// Light on the capsule under the pointer: glass alone answers a press and nothing before it.
    static func wash(_ prominence: Prominence, hovering: Bool, enabled: Bool) -> Color {
        guard hovering, enabled else { return .clear }
        if case .tinted = prominence { return .white.opacity(0.14) }
        return DS.Color.primaryText.opacity(0.1)
    }

    private struct Chrome: View {
        let configuration: Configuration
        let style: GlassCapsuleButtonStyle

        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var hovering = false

        var body: some View {
            configuration.label
                .opacity(isEnabled ? 1 : DS.Opacity.disabled)
                .padding(.horizontal, style.horizontalPadding)
                .frame(minWidth: style.minWidth, minHeight: style.height, maxHeight: style.height)
                .foregroundStyle(style.foreground)
                .background {
                    style.fill
                    Capsule().fill(GlassCapsuleButtonStyle.wash(style.prominence, hovering: hovering, enabled: isEnabled))
                }
                .contentShape(Capsule())
                .glassEffect(.regular.interactive(), in: Capsule())
                .overlay {
                    if contrast == .increased {
                        Capsule()
                            .strokeBorder(.primary.opacity(0.5), lineWidth: 1)
                            .accessibilityHidden(true)
                    }
                }
                .brightness(configuration.isPressed ? -0.08 : 0)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .rowStateAnimation(hovering)
                .onHover { hovering = $0 }
        }
    }

    private var foreground: Color {
        switch prominence {
        case .standard: DS.Color.primaryText
        case .secondary: DS.Color.secondaryText
        case .tinted(_, let ink): ink
        }
    }

    /// Solid rather than a glass tint, which greys out while the window is inactive.
    @ViewBuilder
    private var fill: some View {
        if case .tinted(let tint, _) = prominence {
            Capsule().fill(tint)
        }
    }
}
