import SwiftUI

extension View {
    /// Centres the content in the transcript's reading measure, with the page gutters either side.
    func readingColumnFrame(_ step: TranscriptTextStep) -> some View {
        frame(maxWidth: DS.Layout.readingColumn(step), alignment: .leading)
            .padding(.horizontal, DS.Spacing.large)
            .frame(maxWidth: .infinity)
    }
}
