import SwiftUI
import ParolaCore

/// The live-transcription look: settled text, the words that just arrived dimmed, a caret at the end.
enum StreamingReveal {
    static let caretBlinkPeriod: Double = 0.6
    static let caretGlyph = "\u{258F}"

    /// How far the words that have just arrived are held back, in the demo card as well as the live pane.
    static let freshOpacity: Double = 0.5

    @MainActor static func attributed(settled: String, fresh: String) -> AttributedString {
        var text = AttributedString(settled)
        text.foregroundColor = DS.Color.primaryText
        if !fresh.isEmpty {
            var tail = AttributedString(fresh)
            tail.foregroundColor = DS.Color.primaryText.opacity(freshOpacity)
            text.append(tail)
        }
        return text
    }

    @MainActor static func caret(visible: Bool) -> Text {
        Text(verbatim: caretGlyph)
            .foregroundStyle(DS.Color.accentInk.opacity(visible ? 1 : 0))
    }
}

/// The live pane's words: each partial shows the words it added dimmed, until that same partial settles them.
struct LiveTextReveal {
    static let windowChars = 2000

    private(set) var text = AttributedString()
    private var latest = ""
    private var shown = ""
    private var hasFresh = false

    @MainActor mutating func show(_ partial: String) {
        let window = StreamingText.tail(of: partial, maxChars: Self.windowChars)
        let parts = StreamingText.split(shown: shown, latest: window)
        latest = partial
        shown = window
        hasFresh = !parts.fresh.isEmpty
        text = StreamingReveal.attributed(settled: parts.settled, fresh: parts.fresh)
    }

    /// False once a newer partial has arrived, or when `partial` dimmed nothing: settling then would redraw the text for nothing.
    func settles(_ partial: String) -> Bool {
        hasFresh && partial == latest
    }

    @MainActor mutating func settle() {
        hasFresh = false
        text = StreamingReveal.attributed(settled: shown, fresh: "")
    }
}
