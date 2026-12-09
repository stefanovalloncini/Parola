import Foundation

/// How much less than measured word times a transcript has, for a reader to be told.
public enum TranscriptTimingCaveat: Sendable, Equatable {
    /// The lines are timed; the words have no times of their own.
    case segmentsOnly
    /// No time was measured: every word's time was shared out over the stretch it falls in.
    case approximate
}

extension Transcript {
    /// Nil while any word's time was measured from the audio, and for a transcript with no text.
    public var timingCaveat: TranscriptTimingCaveat? {
        var hasText = false
        var hasWords = false
        for segment in segments {
            if !hasText, segment.text.contains(where: { !$0.isWhitespace }) { hasText = true }
            for word in segment.words ?? [] {
                guard word.estimated == true else { return nil }
                hasWords = true
            }
        }
        guard hasText else { return nil }
        return hasWords ? .approximate : .segmentsOnly
    }
}
