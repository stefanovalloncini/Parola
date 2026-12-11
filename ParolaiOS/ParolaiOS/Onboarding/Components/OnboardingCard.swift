import SwiftUI

extension View {
    func onboardingCard(selected: Bool = false) -> some View {
        modifier(OnboardingCardStyle(selected: selected))
    }
}

private struct OnboardingCardStyle: ViewModifier {
    let selected: Bool

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        content
            .background {
                shape
                    .fill(Color(.secondarySystemGroupedBackground))
                    .overlay { if selected { shape.fill(DS.Color.brand.opacity(colorScheme == .dark ? 0.14 : 0.10)) } }
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.05), radius: 1, y: 1)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.05), radius: 12, y: 8)
            }
            .overlay {
                shape.strokeBorder(
                    selected ? DS.Color.accentFill : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                    lineWidth: selected ? 2 : 1
                )
            }
            .contentShape(shape)
    }
}

struct OnboardingIconChip: View {
    let symbol: String
    var side: CGFloat = 36

    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1

    var body: some View {
        let scaled = side * min(textScale, 1.5)
        Image(systemName: symbol)
            .font(.system(size: scaled * 0.5, weight: .medium))
            .foregroundStyle(DS.Color.accentInk)
            .frame(width: scaled, height: scaled)
            .background(
                RoundedRectangle(cornerRadius: scaled * 0.28, style: .continuous)
                    .fill(DS.Color.brand.opacity(0.14))
            )
            .accessibilityHidden(true)
    }
}

extension Text {
    func onboardingPill() -> some View {
        font(.caption.weight(.semibold))
            .foregroundStyle(DS.Color.accentInk)
            .padding(.horizontal, 10)
            .frame(minHeight: 24)
            .background(Capsule().fill(DS.Color.selectionWash))
    }
}
