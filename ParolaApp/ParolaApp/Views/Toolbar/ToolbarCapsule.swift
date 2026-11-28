import SwiftUI

/// The glass Record and the take capsule share: 36 pt tall, plain, with an Increase Contrast stroke. Nothing in the environment tints it.
struct ToolbarCapsuleChrome: ViewModifier {
    nonisolated static let height: CGFloat = 36

    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .foregroundStyle(.primary)
            .frame(height: Self.height)
            .glassEffect(.regular, in: .capsule)
            .overlay {
                if contrast == .increased {
                    Capsule()
                        .strokeBorder(.primary.opacity(0.5), lineWidth: 1)
                        .accessibilityHidden(true)
                }
            }
            .fixedSize()
    }
}

extension View {
    func toolbarCapsule() -> some View {
        modifier(ToolbarCapsuleChrome())
    }
}

/// One target inside a toolbar capsule: labels dim while pressed or disabled, and an inset capsule lights under the pointer while the glass holds still.
struct CapsuleSegmentStyle: ButtonStyle {
    /// How far the wash sits inside the segment: 3 pt in a take capsule, none on a toolbar item that is already the wash's size.
    var inset: CGFloat = 3

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, isEnabled: isEnabled, inset: inset)
    }

    private struct Chrome: View {
        let configuration: Configuration
        let isEnabled: Bool
        let inset: CGFloat
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(
                    Capsule()
                        .fill(fill)
                        .padding(inset)
                )
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : DS.Opacity.disabled)
                .onHover { hovering = $0 }
                .rowStateAnimation(hovering)
        }

        private var fill: Color {
            if configuration.isPressed { return DS.Palette.pillFillHover }
            return isEnabled && hovering ? DS.Palette.surfaceHover : .clear
        }
    }
}

/// The hairline between a capsule's segments: the Record, read and capsule splits all draw this one.
struct CapsuleDivider: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Capsule()
            .fill(.primary.opacity(contrast == .increased ? 0.5 : 0.25))
            .frame(width: 1, height: 14)
            .accessibilityHidden(true)
    }
}

/// A button and the menu beside it as a pair of toolbar items: a native split button draws a shape of its own and cuts the capsule it sits in.
struct ToolbarSplit<Glyph: View, MenuContent: View>: View {
    let action: () -> Void
    let title: LocalizedStringKey
    let help: Text
    let leaf: String
    let menuHelp: LocalizedStringKey
    let menuLeaf: String
    @ViewBuilder var glyph: Glyph
    @ViewBuilder var menu: MenuContent

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                glyph
                    .frame(width: 34, height: 28)
                    .contentShape(Capsule())
            }
            .buttonStyle(CapsuleSegmentStyle(inset: 0))
            .help(help)
            .accessibilityLabel(title)
            .axLeaf(leaf)
            CapsuleDivider()
            Menu {
                menu
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 26, height: 28)
                    .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(CapsuleSegmentStyle(inset: 0))
            .menuIndicator(.hidden)
            .fixedSize()
            .help(menuHelp)
            .accessibilityLabel(Text(menuHelp))
            .axLeaf(menuLeaf)
        }
        .toolbarInk()
    }
}

/// The ink of controls drawn inside a toolbar capsule: primary while the window is active, and secondary, as the system's own items turn, while it is not.
private struct ToolbarInk: ViewModifier {
    @Environment(\.controlActiveState) private var activeState

    func body(content: Content) -> some View {
        content.foregroundStyle(activeState == .inactive ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
    }
}

extension View {
    func toolbarInk() -> some View {
        modifier(ToolbarInk())
    }
}
