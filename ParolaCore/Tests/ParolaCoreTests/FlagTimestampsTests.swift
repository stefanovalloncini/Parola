import Foundation
import Testing
@testable import ParolaCore

@Suite("Flags as timestamps")
struct FlagTimestampsTests {
    private let segments = [
        TranscriptSegment(id: 0, start: 3, end: 8, text: "Hello and welcome to the show, everyone, it's good to be back."),
        TranscriptSegment(id: 1, start: 8, end: 12, text: "   "),
        TranscriptSegment(id: 2, start: 14, end: 20, text: "The budget comes first!"),
        TranscriptSegment(id: 3, start: 3700, end: 3725, text: "Questions…"),
    ]

    @Test("with chapters, each flag reads as the chapter it falls in, in time order, past an hour as H:MM:SS")
    func chapters() {
        let flags = [EntryFlag(time: 3723.4), EntryFlag(time: 15), EntryFlag(time: 61.9)]
        let chapters = [Chapter(title: "Money", start: 60), Chapter(title: "Opening", start: 0), Chapter(title: "Q&A", start: 3600)]
        #expect(FlagTimestamps.text(for: flags, chapters: chapters, segments: segments) == "00:15 Opening\n01:01 Money\n1:02:03 Q&A")
    }

    @Test("without chapters, a flag reads as about eight opening words of the line spoken there, with no trailing punctuation")
    func words() {
        let flags = [EntryFlag(time: 5), EntryFlag(time: 10), EntryFlag(time: 3710)]
        #expect(FlagTimestamps.text(for: flags, chapters: [], segments: segments) == """
        00:05 Hello and welcome to the show, everyone, it's
        00:10 The budget comes first
        1:01:50 Questions
        """)
    }

    @Test("a flag before the first word takes the first line; one after the last line, or with no words at all, is its time alone")
    func edges() {
        let flags = [EntryFlag(time: 0), EntryFlag(time: 4000)]
        #expect(FlagTimestamps.text(for: flags, chapters: [], segments: segments) == "00:00 Hello and welcome to the show, everyone, it's\n1:06:40")
        #expect(FlagTimestamps.text(for: [EntryFlag(time: 1)], chapters: [], segments: []) == "00:01")
        #expect(FlagTimestamps.text(for: [], chapters: [], segments: segments).isEmpty)
    }

    @Test("a flag's own name comes first; a flag before the first chapter falls back to the words")
    func namesAndEarlyFlags() {
        let chapters = [Chapter(title: "Money", start: 14)]
        let flags = [EntryFlag(time: 15, label: "  Ask about\nthe numbers "), EntryFlag(time: 4)]
        #expect(FlagTimestamps.text(for: flags, chapters: chapters, segments: segments) == """
        00:04 Hello and welcome to the show, everyone, it's
        00:15 Ask about the numbers
        """)
    }
}
