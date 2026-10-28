import SwiftUI
import ParolaCore

/// The bounds of the turn under the playhead, handed up so one capsule is drawn for the whole list.
struct NowBarKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct NowBar: View {
    let anchor: Anchor<CGRect>?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            if let anchor {
                let rect = proxy[anchor]
                Capsule()
                    .fill(DS.Color.accentFill)
                    .frame(width: 3, height: rect.height)
                    .offset(x: -DS.Layout.nowBarGap - 3, y: rect.minY)
                    .animation(reduceMotion ? nil : DS.Motion.nowMarker, value: rect)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The hairline down the middle of a translation pair's gutter.
struct PairDivider: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        DS.Palette.divider
            .frame(width: 1 / displayScale)
            .frame(maxHeight: .infinity)
            .allowsHitTesting(false)
    }
}

/// Names the two columns of a side-by-side translation, once, under the title block.
struct TranslationColumnLabels: View {
    let pairColumn: CGFloat?
    var inset: CGFloat = 0

    @Environment(AppModel.self) private var model

    var body: some View {
        if let pairColumn, let transcript = model.transcript, let translation = transcript.translation {
            HStack(spacing: DS.Layout.readingPairGutter) {
                SectionCaption(Text(verbatim: LanguageDisplay.name(for: transcript.language) ?? ""), level: .nested)
                    .frame(width: pairColumn, alignment: .leading)
                SectionCaption(Text(verbatim: LanguageDisplay.name(for: translation.targetLanguage) ?? ""), level: .nested)
                    .frame(width: pairColumn, alignment: .leading)
            }
            .padding(.horizontal, inset)
            .padding(.bottom, DS.Spacing.regular)
            .accessibilityHidden(true)
        }
    }
}

/// The scroll targets on screen, kept in a box that scrolling can write without redrawing the list.
final class VisibleTargets {
    var ids: Set<Int> = []
}
