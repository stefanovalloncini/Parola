import SwiftUI
import ParolaCore

/// The caret at the end of text that is still coming in.
enum StreamingReveal {
    static let caretBlinkPeriod: Double = 0.6
    static let caretGlyph = "\u{258F}"

    @MainActor static func caret(visible: Bool) -> Text {
        Text(verbatim: caretGlyph)
            .foregroundStyle(DS.Color.accentInk.opacity(visible ? 1 : 0))
    }
}
