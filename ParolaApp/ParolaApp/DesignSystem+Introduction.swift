import SwiftUI

extension DS {
    enum Intro {
        static let chipSide: CGFloat = 32
        static let barButtonHeight: CGFloat = 36
        static let permissionSlotHeight: CGFloat = 28
        static let choiceBadgeSide: CGFloat = 16
        static let vignetteWell = CGSize(width: 120, height: 84)
        static let vignetteInset: CGFloat = 10
        static let anchorFraction: CGFloat = 0.25
        static let shortStageAnchorFraction: CGFloat = 0.20
        static let shortStage: CGFloat = 500
        static let tallStage: CGFloat = 600
    }
}

extension View {
    /// The one card on the introduction's stage: a raised card, because a well disappears on the tinted mesh.
    func introCard() -> some View {
        raisedCard()
    }

    /// An engine card: the raised card with the selection wash and a 2 pt accent ring while it is the chosen one.
    func introChoiceCard(selected: Bool) -> some View {
        modifier(IntroChoiceCard(selected: selected))
    }
}

private struct IntroChoiceCard: ViewModifier {
    let selected: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous)
        content
            .rowChrome(
                selected: selected,
                hovered: false,
                radius: DS.Radius.regular,
                selection: .wash(fill: DS.Color.selectionWash)
            )
            .raisedCard()
            .overlay(shape.strokeBorder(DS.Color.accent, lineWidth: 2).opacity(selected ? 1 : 0))
            .animation(RowChromeAppearance.animation(reduceMotion: reduceMotion), value: selected)
    }
}
