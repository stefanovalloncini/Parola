import Foundation

public enum NotesMarkdownRenderer {
    public static func render(transcript: Transcript, notes: [String: String], title: String) -> String {
        var out = "# \(title) — Notes\n\n"
        let entries = transcript.segments
            .compactMap { segment -> (segment: TranscriptSegment, note: String)? in
                guard let note = notes[String(segment.id)], !note.isEmpty else { return nil }
                return (segment, note)
            }
            .sorted { $0.segment.start < $1.segment.start }
        for entry in entries {
            let stamp = Timecode.format(entry.segment.start)
            let note = listItemBody(entry.note)
            if let speaker = Format.presentationSpeakerLabel(entry.segment.speaker) {
                out += "- **\(stamp) · \(speaker)** — \(note)\n"
            } else {
                out += "- **\(stamp)** — \(note)\n"
            }
        }
        return out
    }

    /// A note's later lines indented under its bullet, each after a hard break, so it stays one item line by line.
    private static func listItemBody(_ note: String) -> String {
        note.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .joined(separator: "  \n  ")
    }
}
