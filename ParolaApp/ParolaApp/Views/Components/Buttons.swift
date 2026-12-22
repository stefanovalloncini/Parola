import SwiftUI

struct DSPillButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case secondary
        /// A quiet capsule for glass faces: toasts, the HUD, the pill.
        case quiet
    }

    enum Size {
        case regular
        case compact
    }

    let kind: Kind
    var size: Size = .regular

    // Computed, not stored: a stored pair would freeze the palette the app launched with.
    static var disabledFill: Color { DS.Palette.subtleFill }
    static var disabledLabel: Color { DS.Color.secondaryText }

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, kind: kind, size: size)
    }

    private struct Chrome: View {
        let configuration: Configuration
        let kind: Kind
        let size: Size

        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(DS.Font.bodyStrong)
                .foregroundStyle(foreground)
                .frame(minWidth: size == .regular ? 104 : nil, minHeight: size == .regular ? 36 : 28)
                .padding(.horizontal, size == .regular ? DS.Spacing.medium : DS.Spacing.regular)
                .background(background(pressed: configuration.isPressed))
                .clipShape(Capsule())
                .overlay {
                    if kind == .secondary {
                        Capsule().strokeBorder(DS.Color.separator, lineWidth: 0.5)
                    }
                }
                .opacity(dimsWholeView && !isEnabled ? DS.Opacity.disabled : (configuration.isPressed ? 0.85 : 1.0))
                .contentShape(Capsule())
                .rowStateAnimation(hovering)
                .onHover { hovering = $0 }
        }

        /// Only the neutral pills fade whole: the primary swaps its pair instead, so neither half thins out.
        private var dimsWholeView: Bool { kind != .primary }

        private var foreground: Color {
            switch kind {
            case .primary: return isEnabled ? DS.Color.onAccent : DSPillButtonStyle.disabledLabel
            case .secondary, .quiet: return DS.Color.primaryText
            }
        }

        /// The primary pill is the chosen one, and a chosen row takes no hover.
        private func background(pressed: Bool) -> Color {
            switch kind {
            case .primary:
                return isEnabled ? DS.Color.accentFill.opacity(pressed ? 0.85 : 1.0) : DSPillButtonStyle.disabledFill
            case .secondary:
                return isEnabled && hovering ? DS.Palette.pillFillHover : DS.Color.surfaceElevated
            case .quiet:
                return isEnabled && hovering ? DS.Palette.pillFillHover : DS.Palette.pillFill
            }
        }
    }
}

extension View {
    func sheetPrimaryAction() -> some View {
        buttonStyle(.borderedProminent).controlSize(.large)
    }

    func sheetSecondaryAction() -> some View {
        sheetButton().controlSize(.large)
    }

    /// A key window would draw the sheet's accent tint into a bordered button's label; the system's grey reads native.
    func sheetButton() -> some View {
        buttonStyle(.bordered).tint(nil)
    }
}

/// A drawn icon chip for a pull-down: `.borderlessButton` hands the label to AppKit, which drops it.
struct DSIconChipButtonStyle: ButtonStyle {
    var side: CGFloat = 22
    /// A chip carrying a word instead of a glyph: `side` is then only its height, and the label sets the width.
    var fitsLabel = false

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, side: side, fitsLabel: fitsLabel)
    }

    /// The pointer already lights the chip, so a press dims it: a click whose result paints late still shows it landed.
    static func opacity(enabled: Bool, pressed: Bool) -> Double {
        guard enabled else { return DS.Opacity.disabled }
        return pressed ? 0.85 : 1
    }

    private struct Chrome: View {
        let configuration: Configuration
        let side: CGFloat
        let fitsLabel: Bool

        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(DS.Font.bodyStrong)
                .foregroundStyle(DS.Color.secondaryText)
                .padding(.horizontal, fitsLabel ? DS.Spacing.snug : 0)
                .frame(width: fitsLabel ? nil : side, height: side)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                        .fill(lit ? DS.Palette.pillFillHover : DS.Color.surfaceElevated)
                )
                .opacity(DSIconChipButtonStyle.opacity(enabled: isEnabled, pressed: configuration.isPressed))
                .contentShape(RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous))
                .rowStateAnimation(hovering)
                .onHover { hovering = $0 }
        }

        private var lit: Bool { configuration.isPressed || (isEnabled && hovering) }
    }
}

/// A glyph-only button: bare at rest, with a target larger than its glyph that lights on hover and press.
struct GlyphButtonStyle: ButtonStyle {
    var width: CGFloat
    var height: CGFloat
    /// Inks the glyph with the environment tint, as `.borderless` does.
    var tinted: Bool
    /// A toggle that is on rests on this fill and, like a selected row, takes no hover.
    var selectedFill: Color?
    var form: Form

    enum Form {
        case rounded
        /// Transport targets: Now Reading, the media band, controls inside floating faces.
        case circle
    }

    static let defaultSide: CGFloat = 24
    static let shape = RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)

    init(
        width: CGFloat = GlyphButtonStyle.defaultSide,
        height: CGFloat = GlyphButtonStyle.defaultSide,
        tinted: Bool = false,
        selectedFill: Color? = nil,
        form: Form = .rounded
    ) {
        self.width = width
        self.height = height
        self.tinted = tinted
        self.selectedFill = selectedFill
        self.form = form
    }

    init(side: CGFloat, tinted: Bool = false, form: Form = .rounded) {
        self.init(width: side, height: side, tinted: tinted, form: form)
    }

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, style: self)
    }

    private struct Chrome: View {
        let configuration: Configuration
        let style: GlyphButtonStyle

        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        private var highlight: AnyShape {
            style.form == .circle ? AnyShape(Circle()) : AnyShape(GlyphButtonStyle.shape)
        }

        var body: some View {
            let appearance = GlyphButtonAppearance(
                hovered: hovering,
                pressed: configuration.isPressed,
                enabled: isEnabled,
                selectedFill: style.selectedFill
            )
            configuration.label
                .foregroundStyle(style.tinted ? AnyShapeStyle(.tint) : AnyShapeStyle(.foreground))
                .frame(width: style.width, height: style.height)
                .background(highlight.fill(appearance.fill))
                .opacity(appearance.opacity)
                .contentShape(style.form == .circle ? AnyShape(Circle()) : AnyShape(Rectangle()))
                .rowStateAnimation(hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// What a glyph button draws in one state: a chosen toggle keeps its fill, and a press outranks a hover.
struct GlyphButtonAppearance: Equatable {
    var fill: Color
    var opacity: Double

    static var hoverFill: Color { DS.Palette.surfaceHover }
    static var pressedFill: Color { DS.Palette.pillFillHover }

    init(hovered: Bool, pressed: Bool, enabled: Bool, selectedFill: Color? = nil) {
        opacity = enabled ? 1 : DS.Opacity.disabled
        if let selectedFill {
            fill = selectedFill
        } else if !enabled {
            fill = .clear
        } else if pressed {
            fill = Self.pressedFill
        } else {
            fill = hovered ? Self.hoverFill : .clear
        }
    }
}

/// `.plain` that answers the pointer: words or a sign with nothing behind them until it is over them. The light reaches past the
/// label, so putting it on a button moves nothing.
struct QuietButtonStyle: ButtonStyle {
    var reach = CGSize(width: 5, height: 3)
    var isChosen = false

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, reach: reach, isChosen: isChosen)
    }

    private struct Chrome: View {
        let configuration: Configuration
        let reach: CGSize
        let isChosen: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : DS.Opacity.disabled)
                .contentShape(Rectangle())
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isEnabled && hovering && !isChosen ? DS.Palette.surfaceHover : .clear)
                        .padding(.horizontal, -reach.width)
                        .padding(.vertical, -reach.height)
                }
                .rowStateAnimation(hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// `.plain` for a label with a fill of its own: the light goes over it, in its capsule or circle.
struct WashOverButtonStyle: ButtonStyle {
    var tinted: Bool
    var isChosen = false

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, tinted: tinted, isChosen: isChosen)
    }

    private struct Chrome: View {
        let configuration: Configuration
        let tinted: Bool
        let isChosen: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : DS.Opacity.disabled)
                .contentShape(Capsule())
                .modifier(HoverWash(tinted: tinted, isChosen: isChosen))
        }
    }
}

struct HoverWash: ViewModifier {
    let tinted: Bool
    var isChosen = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .overlay {
                Capsule()
                    .fill(GlassCapsuleButtonStyle.wash(
                        tinted ? .tinted(.clear) : .standard, hovering: hovering && !isChosen, enabled: isEnabled
                    ))
                    .allowsHitTesting(false)
            }
            .rowStateAnimation(hovering)
            .onHover { hovering = $0 }
    }
}

extension ButtonStyle where Self == QuietButtonStyle {
    static var quiet: QuietButtonStyle { QuietButtonStyle() }
}

/// A row's own sign buttons, so a list reads as its text: light at rest, stronger with the pointer on the row, and in full ink
/// with the hover light under the pointer, red when the button deletes. The row says where the pointer is with `lightsRowActions()`.
struct RowActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration)
    }

    private struct Chrome: View {
        static let side: CGFloat = 20

        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.pointerIsOnRow) private var pointerIsOnRow
        @State private var hovering = false

        var body: some View {
            let appearance = GlyphButtonAppearance(hovered: hovering, pressed: configuration.isPressed, enabled: isEnabled)
            configuration.label
                .fontWeight(isLit || pointerIsOnRow ? .regular : .light)
                .foregroundStyle(ink)
                .frame(width: Self.side, height: Self.side)
                .background(RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous).fill(appearance.fill))
                .opacity(appearance.opacity)
                .contentShape(Rectangle())
                .rowStateAnimation([hovering, pointerIsOnRow])
                .onHover { hovering = $0 }
                // The light reaches past the space the sign takes, so a row stays as tall as its text.
                .padding(.horizontal, -DS.Spacing.hair)
                .padding(.vertical, -DS.Spacing.tight)
        }

        private var isLit: Bool { isEnabled && (hovering || configuration.isPressed) }

        private var ink: Color {
            if isLit { return configuration.role == .destructive ? DS.Color.dangerText : DS.Color.primaryText }
            return pointerIsOnRow ? DS.Color.primaryText.opacity(0.8) : DS.Color.secondaryText
        }
    }
}

extension ButtonStyle where Self == RowActionButtonStyle {
    static var rowAction: RowActionButtonStyle { RowActionButtonStyle() }
}

extension EnvironmentValues {
    @Entry var pointerIsOnRow = false
}

extension View {
    /// Tells the `.rowAction` buttons of a form's row that the pointer is on it; they redraw, the row and its list don't.
    func lightsRowActions() -> some View {
        modifier(LightsRowActions())
    }
}

private struct LightsRowActions: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .environment(\.pointerIsOnRow, hovering)
            .contentShape(Rectangle().inset(by: -FormRowMetrics.margin))
            .onHover { hovering = $0 }
    }
}
