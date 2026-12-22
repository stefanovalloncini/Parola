import Foundation

public enum TranscriptOutline {
    public struct Entry: Equatable, Sendable, Identifiable {
        public let id: String
        public let start: Double
        public let title: String
        public let speaker: String?

        public init(id: String, start: Double, title: String, speaker: String? = nil) {
            self.id = id
            self.start = start
            self.title = title
            self.speaker = speaker
        }
    }

    public static func entries(
        for transcript: Transcript,
        chapters: [Chapter],
        gapSeconds: Double = 120
    ) -> [Entry] {
        if !chapters.isEmpty {
            return chapters.map { Entry(id: $0.id, start: $0.start, title: $0.title, speaker: nil) }
        }
        return derive(segments: transcript.segments, gapSeconds: gapSeconds)
    }

    private static func derive(segments: [TranscriptSegment], gapSeconds: Double) -> [Entry] {
        var entries: [Entry] = []
        var lastSpeaker: String?
        var lastStart: Double = -.infinity
        for segment in segments {
            guard let title = title(from: segment.text) else { continue }
            let speaker = segment.speaker.flatMap { $0.isEmpty ? nil : $0 }
            let speakerChanged = speaker != nil && speaker != lastSpeaker
            let gapElapsed = segment.start - lastStart >= gapSeconds
            if entries.isEmpty || speakerChanged || gapElapsed {
                entries.append(Entry(
                    id: "seg-\(segment.id)",
                    start: segment.start,
                    title: title,
                    speaker: speaker
                ))
                lastSpeaker = speaker
                lastStart = segment.start
            }
        }
        return entries
    }

    /// An outline row's name for a line: its first sentence when that is six words or fewer, else six words and "…". Nil when the line holds no word.
    public static func title(from text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace).drop { !$0.contains { $0.isLetter || $0.isNumber } }
        guard !words.isEmpty else { return nil }
        var head = words.prefix(6)
        var isCut = words.count > head.count
        if let end = head.firstIndex(where: endsSentence) {
            head = words[words.startIndex...end]
            isCut = false
        }
        var title = head.joined(separator: " ")
        while let last = title.last, last.isWhitespace || ".,;:-–—".contains(last) {
            title.removeLast()
        }
        return isCut ? title + "…" : title
    }

    private static func endsSentence(_ word: Substring) -> Bool {
        guard let last = word.last(where: { !"\"'”’»)]".contains($0) }) else { return false }
        return ".?!…。？！".contains(last)
    }
}
