import Foundation

/// Normalizes a raw ASR segment's text: trims surrounding whitespace and collapses to "" when
/// the text carries no spoken content — only punctuation or symbols, as Whisper emits for silence
/// ("..."). Returning "" lets the existing empty-segment-drop path remove the non-speech artifact.
enum SpokenText {
    static func normalized(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains(where: { $0.isLetter || $0.isNumber }) ? trimmed : ""
    }

    /// Leaves out what Whisper writes for a stretch of silence. Nobody says it, and a dictation would type it into a document.
    static func withoutBlankMarker(_ text: String) -> String {
        let marker = /\[\s*(?:BLANK_AUDIO|silence|no speech)\s*\]/.ignoresCase()
        guard text.contains("["), text.contains(marker) else { return text }
        return text.split(separator: marker).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}
