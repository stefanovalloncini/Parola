import Foundation

/// Walks the blocks a SubRip or WebVTT file is made of: a time line with `-->`, and the lines of text under it.
struct SubtitleReader {
    private let lines: [String]
    private var index = 0
    private var segments: [TranscriptSegment] = []

    init(_ raw: String) {
        lines = raw
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    var line: String? { index < lines.count ? lines[index] : nil }

    mutating func skipLine() { index += 1 }

    mutating func skipLines(while matches: (String) -> Bool) {
        while let line, matches(line) { index += 1 }
    }

    /// The first line of the next block; nil at the end of the file.
    mutating func nextBlock() -> String? {
        skipLines(while: Self.isBlank)
        return line
    }

    /// Keeps the cue whose time line is the current one; any other line is passed over.
    mutating func readCue() {
        let times = line.flatMap(Self.times)
        skipLine()
        guard let times else { return }
        var textLines: [String] = []
        while let line, !Self.isBlank(line) {
            textLines.append(SubtitleMarkup.stripInlineTags(line))
            skipLine()
        }
        let text = SubtitleMarkup.decodeEntities(
            textLines
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        )
        guard !text.isEmpty else { return }
        segments.append(TranscriptSegment(id: segments.count, start: times.start, end: times.end, text: text))
    }

    func transcript(modelName: String) -> Transcript {
        let ordered = segments.chronologicallyOrdered()
        return Transcript(
            segments: ordered,
            language: "unknown",
            modelName: modelName,
            durationSeconds: ordered.map(\.end).max()
        )
    }

    static func isBlank(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).isEmpty
    }

    static func times(_ line: String) -> (start: Double, end: Double)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2 else { return nil }
        let startSide = parts[0].trimmingCharacters(in: .whitespaces)
        let endSide = parts[1].trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? parts[1]
        guard let start = Format.parseClockTimestamp(startSide), let end = Format.parseClockTimestamp(endSide) else {
            return nil
        }
        return (start, end)
    }
}
