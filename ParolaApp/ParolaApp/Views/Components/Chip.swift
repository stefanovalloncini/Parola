import SwiftUI

struct Chip: View {
    enum Size {
        case compact
        case regular
        case prominent
    }

    enum Style {
        case elevated
        case subtle
    }

    var title: LocalizedStringKey = ""
    /// Bypasses `title`'s localization + markdown parsing for runtime data (e.g. speaker names that can contain `*` or `_`).
    var verbatimTitle: String? = nil
    var tint: Color? = nil
    var isSelected: Bool
    var size: Size = .compact
    var weight: Font.Weight = .medium
    var style: Style = .elevated
    var selectedFill: Color = DS.Color.accentFill
    var bordered: Bool = true
    var identifier: String? = nil
    var help: String? = nil
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let tint {
                    Circle()
                        .fill(isSelected ? DS.Color.onAccent : tint)
                        .frame(width: 8, height: 8)
                }
                titleLabel
                    .font(size.font(weight: weight))
                    .foregroundStyle(foreground)
                    .lineLimit(1)
            }
            .chipChrome(
                isSelected: isSelected,
                size: size,
                style: style,
                hovering: hovering,
                selectedFill: selectedFill,
                bordered: bordered
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .modifier(OptionalHelp(help: help))
        .modifier(OptionalIdentifier(identifier: identifier))
        .modifier(SelectedTrait(isSelected: isSelected))
    }

    private var titleLabel: Text {
        if let verbatimTitle {
            return Text(verbatim: verbatimTitle)
        }
        return Text(title)
    }

    private var foreground: Color {
        switch style {
        case .elevated:
            return isSelected ? DS.Color.onAccent : .primary.opacity(0.85)
        case .subtle:
            return isSelected ? DS.Color.onAccent : .primary
        }
    }

}

extension View {
    /// The capsule every chip-style filter wears: `Chip` for buttons, `ChipButtonStyle` for pull-downs.
    func chipChrome(
        isSelected: Bool,
        size: Chip.Size = .compact,
        style: Chip.Style = .elevated,
        hovering: Bool = false,
        pressed: Bool = false,
        selectedFill: Color = DS.Color.accentFill,
        bordered: Bool = true,
        border overrideBorder: Color? = nil,
        horizontalPadding: CGFloat? = nil
    ) -> some View {
        let fill: Color
        let lit = hovering || pressed
        if isSelected {
            fill = selectedFill
        } else {
            switch style {
            case .elevated: fill = lit ? DS.Color.surfaceElevated : DS.Color.surfaceElevated.opacity(0.6)
            case .subtle: fill = lit ? DS.Color.surfaceElevated : Color.primary.opacity(0.06)
            }
        }
        let border: Color = bordered
            ? (overrideBorder ?? (isSelected ? selectedFill.opacity(0.45) : DS.Color.separator.opacity(0.4)))
            : .clear
        return padding(.horizontal, horizontalPadding ?? size.horizontalPadding)
            .frame(height: size.height)
            .background(Capsule(style: .continuous).fill(fill))
            .overlay(Capsule(style: .continuous).strokeBorder(border, lineWidth: 0.5))
            .contentShape(Capsule(style: .continuous))
            .rowStateAnimation(RowChromeState(selected: isSelected, hovered: hovering))
    }
}

/// A filter chip that opens a menu: `.borderlessButton` would replace the label with an AppKit title.
struct ChipButtonStyle: ButtonStyle {
    var isSelected: Bool
    var size: Chip.Size = .compact
    var weight: Font.Weight = .medium
    var style: Chip.Style = .elevated

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, isSelected: isSelected, size: size, weight: weight, style: style)
    }

    private struct Chrome: View {
        let configuration: Configuration
        let isSelected: Bool
        let size: Chip.Size
        let weight: Font.Weight
        let style: Chip.Style
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(size.font(weight: weight))
                .foregroundStyle(isSelected ? DS.Color.onAccent : Color.primary.opacity(style == .subtle ? 1 : 0.85))
                .chipChrome(
                    isSelected: isSelected,
                    size: size,
                    style: style,
                    hovering: hovering,
                    pressed: configuration.isPressed
                )
                .onHover { hovering = $0 }
                .opacity(configuration.isPressed ? 0.85 : 1)
        }
    }
}

extension Chip.Size {
    func font(weight: Font.Weight) -> Font {
        switch self {
        case .compact: return DS.Font.caption.weight(weight)
        case .regular: return DS.Font.secondary.weight(weight)
        case .prominent: return DS.Font.body.weight(weight)
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .compact, .regular: return 10
        case .prominent: return 12
        }
    }

    var height: CGFloat {
        switch self {
        case .compact: return 22
        case .regular: return 24
        case .prominent: return 28
        }
    }
}

struct OptionalHelp: ViewModifier {
    let help: String?
    func body(content: Content) -> some View {
        if let help { content.help(help) } else { content }
    }
}

private struct OptionalIdentifier: ViewModifier {
    let identifier: String?
    func body(content: Content) -> some View {
        if let identifier { content.accessibilityIdentifier(identifier) } else { content }
    }
}

private struct SelectedTrait: ViewModifier {
    let isSelected: Bool
    func body(content: Content) -> some View {
        content.accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The line between two groups of a header's chips, set in a line of text so it stands on the chips' middle.
struct ChipGroupDivider: View {
    var body: some View {
        Text(verbatim: " ")
            .font(DS.Font.secondary)
            .frame(width: 1)
            .overlay { CapsuleDivider() }
            .accessibilityHidden(true)
    }
}

/// Chips that belong together, as one item of a header's flow: a narrow page breaks between two groups and never inside one.
struct ChipGroup<Chips: View>: View {
    var isLast = false
    @ViewBuilder let chips: Chips

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: DS.Spacing.small) {
            chips
            if !isLast { ChipGroupDivider() }
        }
        .fixedSize()
    }
}

/// A chip that opens a menu narrowing a list. Idle it is a quiet capsule; once it narrows, it shows its value on the accent wash.
struct FilterChipStyle: ButtonStyle {
    var isActive = false
    var showsChevron = true

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, isActive: isActive, showsChevron: showsChevron)
    }

    private struct Chrome: View {
        let configuration: Configuration
        let isActive: Bool
        let showsChevron: Bool

        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var hovering = false

        var body: some View {
            HStack(spacing: DS.Spacing.tight) {
                configuration.label
                    .font(DS.Font.secondary.weight(.medium))
                    .foregroundStyle(isActive ? DS.Color.accentInk : DS.Color.primaryText.opacity(0.85))
                if showsChevron {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(isActive ? DS.Color.accentInk : DS.Color.secondaryText)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(Capsule(style: .continuous).fill(fill))
            .overlay(Capsule(style: .continuous).strokeBorder(border.color, lineWidth: border.width))
            .contentShape(Capsule(style: .continuous))
            .contentShape(.focusEffect, Capsule(style: .continuous))
            .opacity(isEnabled ? 1 : DS.Opacity.disabled)
            .rowStateAnimation(FilterChipState(active: isActive, lit: lit))
            .onHover { hovering = $0 }
        }

        private var lit: Bool { configuration.isPressed || (isEnabled && hovering) }

        private var fill: Color {
            if isActive { return DS.Color.accentWash }
            return lit ? DS.Palette.pillFillHover : DS.Palette.pillFill
        }

        private var border: (color: Color, width: CGFloat) {
            switch (isActive, contrast == .increased) {
            case (true, true): (DS.Color.accentInk, 1)
            case (true, false): (DS.Color.accent.opacity(0.35), 0.5)
            case (false, true): (DS.Color.primaryText.opacity(0.25), 0.5)
            case (false, false): (.clear, 0)
            }
        }
    }
}

private struct FilterChipState: Equatable {
    var active: Bool
    var lit: Bool
}

extension View {
    /// A menu drawn as a filter chip; the chip draws its own chevron, so the menu's is hidden.
    func filterChip(isActive: Bool = false, showsChevron: Bool = true) -> some View {
        menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(FilterChipStyle(isActive: isActive, showsChevron: showsChevron))
            .fixedSize()
    }
}
