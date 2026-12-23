import Foundation

/// A stored transcript and a library answer as the plain text the command line and the MCP server give.
public enum LibraryText {
    /// The title, the day it was recorded, then one line per segment with its start time and speaker.
    public static func entry(title: String, createdAt: Date, transcript: Transcript) -> String {
        var lines = ["# \(title)", "Recorded \(day(createdAt))", ""]
        for segment in transcript.segments {
            let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            let speaker = segment.speaker.flatMap { $0.isEmpty ? nil : "\($0): " } ?? ""
            lines.append("\(Timecode.format(segment.start))  \(speaker)\(body)")
        }
        return lines.joined(separator: "\n")
    }

    /// The answer, then the recordings its [n] point to, then how much was read when that was only parts.
    public static func answer(_ answer: LibraryAnswer) -> String {
        guard !answer.missedPeriod else { return "Nothing was recorded then." }
        guard !answer.foundNothing else { return "No recording in that scope holds the question's words." }
        var parts = [answer.text]
        if !answer.citations.isEmpty {
            let sources = answer.citations.map { "[\($0.number)] `\($0.entryID)` \($0.title), at \(Timecode.format($0.start))" }
            parts.append("Sources:\n" + sources.joined(separator: "\n"))
        }
        if !answer.unsaid.isEmpty { parts.append("Not in the recordings: " + answer.unsaid.joined(separator: ", ")) }
        if let count = answer.readPartsOf {
            parts.append(count == 1 ? "Read parts of this recording." : "Read parts of \(count) recordings.")
        }
        return parts.joined(separator: "\n\n")
    }

    /// The day it was in `timeZone`, this Mac's by default, as `2026-12-23`.
    public static func day(_ date: Date, in timeZone: TimeZone = .current) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())
    }
}
