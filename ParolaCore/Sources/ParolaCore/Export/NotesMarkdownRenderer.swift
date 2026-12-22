import Foundation

public enum NotesMarkdownRenderer {
    /// The notes on the transcript's lines and the ones written about the recording, in one list by time.
    public static func render(
        transcript: Transcript, notes: [String: String], takeNotes: [TakeNote] = [], title: String
    ) -> String {
        let onLines = transcript.segments.compactMap { segment -> (time: Double, line: String)? in
            guard let note = notes[String(segment.id)], !note.isEmpty else { return nil }
            return (segment.start, item(note, at: segment.start, speaker: Format.presentationSpeakerLabel(segment.speaker)))
        }
        let written = takeNotes.tidied().map { (time: $0.time, line: item($0.text, at: $0.time)) }
        let lines = (onLines + written).enumerated()
            .sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
            .map { $0.element.line + "\n" }
        return "# \(title) — Notes\n\n" + lines.joined()
    }

    /// The lines written about a recording as a bulleted list, each under its time; empty when there are none.
    static func list(_ notes: [TakeNote], shift: Double = 0) -> String {
        notes.tidied().map { item($0.text, at: $0.time + shift) }.joined(separator: "\n")
    }

    private static func item(_ note: String, at time: Double, speaker: String? = nil) -> String {
        let head = [Timecode.format(time), speaker].compactMap { $0 }.joined(separator: " · ")
        return "- **\(head)** — \(listItemBody(note))"
    }

    /// A note's later lines indented under its bullet, each after a hard break, so it stays one item line by line.
    private static func listItemBody(_ note: String) -> String {
        note.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .joined(separator: "  \n  ")
    }
}
