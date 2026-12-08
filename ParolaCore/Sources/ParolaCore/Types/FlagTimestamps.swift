import Foundation

public enum FlagTimestamps {
    /// The flags as lines a video description or a note can take, earliest first: each flag's time as ``Timecode`` writes it,
    /// a space, then the flag's own name, else the title of the chapter it falls in, else about eight opening words of the
    /// first line still being spoken at that time. A flag past the last spoken line is its time alone.
    public static func text(for flags: [EntryFlag], chapters: [Chapter], segments: [TranscriptSegment]) -> String {
        flags.sortedByTime().map { flag in
            let stamp = Timecode.format(flag.time)
            guard let words = words(for: flag, chapters: chapters, segments: segments) else { return stamp }
            return stamp + " " + words
        }.joined(separator: "\n")
    }

    static func words(for flag: EntryFlag, chapters: [Chapter], segments: [TranscriptSegment]) -> String? {
        if let name = oneLine(flag.label) { return name }
        let chapter = chapters.filter { $0.start <= flag.time }.max { $0.start < $1.start }
        if let title = oneLine(chapter?.title) { return title }
        let line = segments.first { $0.end > flag.time && !$0.text.allSatisfy(\.isWhitespace) }
        return line.flatMap { openingWords($0.text) }
    }

    static func openingWords(_ text: String, count: Int = 8) -> String? {
        var words = text.split(whereSeparator: \.isWhitespace).prefix(count).joined(separator: " ")
        while let last = words.last, last.isPunctuation { words.removeLast() }
        return oneLine(words)
    }

    private static func oneLine(_ text: String?) -> String? {
        let words = text?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        return words.isEmpty ? nil : words
    }
}
