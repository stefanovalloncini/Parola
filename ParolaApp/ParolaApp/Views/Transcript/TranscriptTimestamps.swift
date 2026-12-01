import ParolaCore

/// How Paragraphs and Segments show a time: hidden, or with milliseconds after the seconds.
struct TranscriptTimestamps: Equatable, Sendable {
    var shown = true
    var milliseconds = false

    func text(_ seconds: Double) -> String? {
        shown ? Timecode.format(seconds, milliseconds: milliseconds) : nil
    }
}
