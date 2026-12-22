import SwiftUI

/// Several controls in one glass capsule.
struct StageControlGroup<Controls: View>: View {
    let named: Bool
    @ViewBuilder let controls: Controls
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 0) { controls }
            .labelStyle(StageControlLabelStyle(named: named))
            // One width for all, so the signs stand at even steps whatever their names measure.
            .buttonStyle(StageGroupButtonStyle(minWidth: named ? 100 : 48))
            .padding(.horizontal, StageGroupButtonStyle.inset)
            .glassEffect(.regular, in: Capsule())
            .overlay {
                if contrast == .increased {
                    Capsule()
                        .strokeBorder(.primary.opacity(0.5), lineWidth: 1)
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct StageControlLabelStyle: LabelStyle {
    let named: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: DS.Spacing.snug) {
            configuration.icon
            if named { configuration.title }
        }
    }
}

/// A control inside a group's glass: bare until the pointer is over it.
struct StageGroupButtonStyle: ButtonStyle {
    /// Between the light under the pointer and the glass around it.
    static let inset: CGFloat = 4
    let minWidth: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, minWidth: minWidth)
    }

    static func wash(hovering: Bool, pressed: Bool, enabled: Bool) -> Color {
        guard enabled, hovering || pressed else { return .clear }
        return DS.Color.primaryText.opacity(pressed ? 0.18 : 0.1)
    }

    private struct Chrome: View {
        let configuration: Configuration
        let minWidth: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .opacity(isEnabled ? 1 : DS.Opacity.disabled)
                .foregroundStyle(DS.Color.primaryText)
                .padding(.horizontal, DS.Spacing.regular)
                .frame(minWidth: minWidth)
                .frame(height: StageControls.buttonHeight - 2 * StageGroupButtonStyle.inset)
                .background(
                    StageGroupButtonStyle.wash(hovering: hovering, pressed: configuration.isPressed, enabled: isEnabled), in: Capsule()
                )
                .padding(.vertical, StageGroupButtonStyle.inset)
                .contentShape(Rectangle())
                .rowStateAnimation(hovering)
                .onHover { hovering = $0 }
        }
    }
}
