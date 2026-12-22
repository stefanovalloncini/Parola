import SwiftUI

/// A small neutral chip: read-only for what a search hit counts, or a label with its dot and a remove button in the inspector.
struct LabelChip: View {
    let title: String
    var tint: LibraryTint?
    /// True where the chip sits on the accent fill of a chosen row.
    var onAccent = false
    var onRemove: (() -> Void)?

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hoveringRemove = false

    var body: some View {
        if let onRemove {
            removable(onRemove)
        } else {
            Text(verbatim: title)
                .font(DS.Font.caption)
                .monospacedDigit()
                .foregroundStyle(onAccent ? DS.Color.onAccent : DS.Color.secondaryText)
                .lineLimit(1)
                .padding(.horizontal, DS.Spacing.snug)
                .padding(.vertical, 1)
                .background(Capsule(style: .continuous).fill(onAccent ? DS.Color.onAccentWash : DS.Palette.subtleFill))
                .fixedSize()
        }
    }

    private func removable(_ onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: DS.Spacing.tight) {
            LabelDot(tint: tint)
            Text(verbatim: title)
                .font(DS.Font.secondary.weight(.medium))
                .foregroundStyle(DS.Color.primaryText)
                .lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(DS.Color.secondaryText)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(hoveringRemove ? DS.Palette.pillFillHover : .clear))
                    .contentShape(Circle())
            }
            .buttonStyle(RemoveChipButtonStyle())
            .onHover { hoveringRemove = $0 }
            .rowStateAnimation(hoveringRemove)
            .accessibilityLabel("Remove label \(title)")
            .axLeaf("Labels.Button.RemoveChip")
        }
        .padding(.leading, DS.Spacing.small)
        .padding(.trailing, 3)
        .frame(height: 22)
        .background(Capsule().fill(DS.Palette.pillFill))
        .overlay {
            if contrast == .increased {
                Capsule().strokeBorder(DS.Palette.divider, lineWidth: 1)
            }
        }
    }
}

private struct RemoveChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}
