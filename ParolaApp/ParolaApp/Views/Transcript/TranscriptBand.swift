import SwiftUI

extension View {
    /// Lays the view on the reading column's width, so a band's controls sit on the text's edges.
    func onReadingColumn(hasTranslation: Bool = false) -> some View {
        modifier(ReadingColumnAlignment(hasTranslation: hasTranslation))
    }

    /// A band comes and goes from the top; under Reduce Motion it only fades.
    func bandTransition(reduceMotion: Bool) -> some View {
        transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
    }
}

private struct ReadingColumnAlignment: ViewModifier {
    let hasTranslation: Bool

    @Environment(AppModel.self) private var model
    @Environment(\.transcriptTextStep) private var step
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        let layout = ReadingLayout(
            step: step,
            sideBySide: model.translationSideBySide && hasTranslation,
            available: width > 0 ? width - 2 * DS.Spacing.large : .infinity
        )
        content
            .frame(maxWidth: layout.width)
            .padding(.horizontal, DS.Spacing.large)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// One strip under the header band: an opaque `band` fill and a hairline, its content on the reading column.
struct TranscriptBand<Content: View>: View {
    var height: CGFloat? = DS.Layout.transcriptBand
    var minHeight: CGFloat?
    var hasTranslation = false
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: minHeight)
            .frame(height: height)
            .onReadingColumn(hasTranslation: hasTranslation)
            .background(DS.Palette.band)
            .overlay(alignment: .bottom) { BandHairline() }
            .accessibilityElement(children: .contain)
    }
}
