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
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? 1 : DS.Opacity.disabled)
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: minWidth, minHeight: height, maxHeight: height)
            .foregroundStyle(foreground)
            .background { fill }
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
