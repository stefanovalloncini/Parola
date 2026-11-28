import SwiftUI

/// The width a reading column is laid out in, kept out of view state: resizing the window re-renders the column only when the reading layout it gives changes.
@MainActor
@Observable
final class ReadingWidth {
    @ObservationIgnored private var available: CGFloat = .infinity
    private var shown: ReadingLayout?

    func layout(step: TranscriptTextStep, sideBySide: Bool) -> ReadingLayout {
        // Reading `shown` ties the caller's body to the layout changing rather than to every width.
        _ = shown
        return ReadingLayout(step: step, sideBySide: sideBySide, available: available)
    }

    func measured(_ width: CGFloat, inset: CGFloat, step: TranscriptTextStep, sideBySide: Bool) {
        available = width > 0 ? width - inset : .infinity
        let next = ReadingLayout(step: step, sideBySide: sideBySide, available: available)
        if next != shown { shown = next }
    }
}
