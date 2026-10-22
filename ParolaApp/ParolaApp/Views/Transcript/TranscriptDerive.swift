import Foundation
import ParolaCore

enum TranscriptDerive {
    /// Up to this many segments the derive fits inside a frame, so it runs inline and the list never lands late.
    static let synchronousCap = 200

    /// Silence at least this long between two segments reads as a new paragraph in the continuous transcript.
    static let paragraphPauseSeconds: TimeInterval = TranscriptParagraphRule.pauseSeconds
}

/// The paragraph rule shared by the continuous transcript's render and the Copy button's pasteboard write.
enum TranscriptParagraphs {
    static func breaksParagraph(
        after previousEnd: Double?,
        start: Double,
        pause: TimeInterval = TranscriptDerive.paragraphPauseSeconds
    ) -> Bool {
        TranscriptParagraphRule.breaksParagraph(after: previousEnd, start: start, pause: pause)
    }
}
