import Foundation

/// A transcript's chapters and flags, as the CLI and the MCP server hand them out.
public struct EntryMarks: Encodable, Sendable, Equatable {
    public let chapters: [Chapter]
    public let flags: [EntryFlag]

    public init(chapters: [Chapter], flags: [EntryFlag]) {
        self.chapters = chapters.sorted { $0.start < $1.start }
        self.flags = flags.sortedByTime()
    }

    public init(document: ParolaDocument) {
        self.init(chapters: document.transcript.chapterList, flags: document.manifest.flags ?? [])
    }

    /// "Chapters" then "Flags", one line each with its time; a list with nothing in it is left out.
    public var text: String {
        var blocks: [String] = []
        if !chapters.isEmpty {
            blocks.append((["Chapters:"] + chapters.map { "\(Timecode.format($0.start))  \($0.title)" }).joined(separator: "\n"))
        }
        if !flags.isEmpty {
            blocks.append((["Flags:"] + flags.map { flag in
                let label = flag.label.flatMap { $0.isEmpty ? nil : "  \($0)" } ?? ""
                return "\(Timecode.format(flag.time))\(label)"
            }).joined(separator: "\n"))
        }
        return blocks.isEmpty ? "No chapters or flags." : blocks.joined(separator: "\n\n")
    }

    public var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? encoder.encode(self)) ?? Data(), as: UTF8.self)
    }
}
