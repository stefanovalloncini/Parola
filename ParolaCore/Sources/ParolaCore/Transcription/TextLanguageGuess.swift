import Foundation
import NaturalLanguage

/// Guesses the dominant language of transcript text with `NaturalLanguage`, for text that carries no language of its own.
public enum TextLanguageGuess {
    private static let sampleLength = 2400
    /// The recognizer goes by the first sentence or two it is given, however much follows, so a longer text is asked about in pieces of this
    /// length and the language of most of them counts.
    private static let pieceLength = 200

    /// ISO 639-1 code of the dominant language, nil when the text carries no usable signal.
    public static func dominantLanguage(of text: String) -> String? {
        var rest = text.prefix(sampleLength)
        var votes: [String: Double] = [:]
        while !rest.isEmpty {
            // What is left over after a cut is too short to go by.
            let piece = rest.count < 2 * pieceLength ? rest : rest.prefix(pieceLength)
            rest = rest.dropFirst(piece.count)
            guard piece.contains(where: \.isLetter) else { continue }
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(String(piece))
            guard let language = recognizer.dominantLanguage else { continue }
            votes[String(language.rawValue.prefix(2)), default: 0] += recognizer.languageHypotheses(withMaximum: 1)[language] ?? 0
        }
        return votes.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    /// The same guess over a run of segments. A long one is sampled from start to end, so a greeting or a few minutes in another
    /// language don't decide for the whole meeting.
    public static func dominantLanguage(of segments: [TranscriptSegment]) -> String? {
        let total = segments.reduce(0) { $0 + $1.text.utf8.count + 1 }
        var sample = ""
        var passed = 0, taken = 0
        for segment in segments {
            passed += segment.text.utf8.count + 1
            guard total <= sampleLength || taken * total < passed * sampleLength else { continue }
            let piece = total <= sampleLength ? segment.text : String(segment.text.prefix(2 * pieceLength))
            if !sample.isEmpty { sample += " " }
            sample += piece
            taken += piece.utf8.count + 1
        }
        return dominantLanguage(of: sample)
    }
}
