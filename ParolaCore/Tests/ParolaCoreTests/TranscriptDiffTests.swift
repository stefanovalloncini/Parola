import Foundation
import Testing
@testable import ParolaCore

@Suite("Transcript diff")
struct TranscriptDiffTests {
    /// One line per string, a second apart, with no word times: the words share out the line's span.
    private func transcript(_ lines: [String]) -> Transcript {
        Transcript(
            segments: lines.enumerated().map { index, text in
                TranscriptSegment(id: index, start: Double(index) * 10, end: Double(index) * 10 + 8, text: text)
            },
            language: "en", modelName: "m"
        )
    }

    /// One line whose words carry measured times, one per `step` seconds from `start`.
    private func timedLine(_ id: Int, _ text: String, start: Double, step: Double = 0.5) -> TranscriptSegment {
        let tokens = text.split(separator: " ").map(String.init)
        let words = tokens.enumerated().map { index, token in
            WordTiming(id: "\(id)-\(index)", word: " " + token, start: start + Double(index) * step,
                       end: start + Double(index) * step + step * 0.8, probability: 1)
        }
        return TranscriptSegment(id: id, start: start, end: start + Double(tokens.count) * step, text: text, words: words)
    }

    private func texts(_ words: [TranscriptDiff.Word], _ range: Range<Int>) -> [String] {
        range.map { words[$0].text }
    }

    @Test("two identical transcripts have no changes and one stretch of the same words")
    func identical() {
        let lines = ["We met on Tuesday.", "The budget is due in March."]
        let diff = TranscriptDiff(previous: transcript(lines), current: transcript(lines), options: .exact)
        #expect(diff.changes.isEmpty)
        #expect(diff.runs == [.same(previous: 0..<10, current: 0..<10)])
        #expect(diff.excerpts(context: 4).isEmpty)
    }

    @Test("two transcripts with no word in common are one change from first word to last")
    func allDifferent() {
        let diff = TranscriptDiff(
            previous: transcript(["alpha beta gamma"]), current: transcript(["uno due tre quattro"])
        )
        #expect(diff.changes.count == 1)
        let change = diff.changes[0]
        #expect(change.kind == .replaced)
        #expect(change.previous == 0..<3)
        #expect(change.current == 0..<4)
        #expect(diff.runs == [.change(0)])
    }

    @Test("an added, a removed and a replaced run each come out as one change of their kind, in order")
    func insertDeleteReplace() {
        let diff = TranscriptDiff(
            previous: transcript(["the quick brown fox jumps over the lazy dog"]),
            current: transcript(["the very quick fox leaps over the lazy old dog"]),
            options: .exact
        )
        #expect(diff.changes.map(\.kind) == [.added, .removed, .replaced, .added])
        #expect(texts(diff.current, diff.changes[0].current) == ["very"])
        #expect(texts(diff.previous, diff.changes[1].previous) == ["brown"])
        #expect(texts(diff.previous, diff.changes[2].previous) == ["jumps"])
        #expect(texts(diff.current, diff.changes[2].current) == ["leaps"])
        #expect(texts(diff.current, diff.changes[3].current) == ["old"])
        #expect(diff.runs.count == 9)
    }

    @Test("case and punctuation make changes only when the options say they count")
    func tolerance() {
        let previous = transcript(["Well, I think so.", "Yes — and no!"])
        let current = transcript(["well i think so", "yes and no"])
        #expect(TranscriptDiff(previous: previous, current: current, options: .tolerant).changes.isEmpty)
        let exact = TranscriptDiff(previous: previous, current: current, options: .exact)
        #expect(exact.changes.map { texts(exact.previous, $0.previous) } == [["Well,", "I"], ["so."], ["Yes", "—"], ["no!"]])
        let caseOnly = TranscriptDiff(
            previous: previous, current: current, options: .init(ignoresCase: true, ignoresPunctuation: false)
        )
        #expect(caseOnly.changes.map { texts(caseOnly.previous, $0.previous) } == [["Well,"], ["so."], ["—"], ["no!"]])
    }

    @Test("ignoring punctuation, a dash on its own rides on the word before it and is shown with it")
    func punctuationRides() {
        let words = TranscriptDiff.words(of: transcript(["— so — we go"]), options: .tolerant)
        #expect(words.map(\.text) == ["— so —", "we", "go"])
        #expect(TranscriptDiff.words(of: transcript(["— so — we go"]), options: .exact).count == 5)
    }

    @Test("a change knows when it was spoken, from the word times where both sides have them")
    func timeRanges() throws {
        let previous = Transcript(segments: [timedLine(0, "we will ship on friday", start: 10)], language: "en", modelName: "m")
        let current = Transcript(segments: [timedLine(0, "we will ship on monday", start: 10)], language: "en", modelName: "m")
        let diff = TranscriptDiff(previous: previous, current: current)
        let change = try #require(diff.changes.first)
        #expect(diff.changes.count == 1)
        #expect(change.start == 12)
        #expect(abs(change.end - 12.4) < 0.0001)
        let excerpt = try #require(diff.excerpts(context: 2).first)
        #expect(excerpt.start == 11)
    }

    @Test("the same word spoken far apart on the two sides is not paired, while untimed words pair by text alone")
    func farApartWordsDontPair() {
        let previous = Transcript(segments: [timedLine(0, "okay", start: 1)], language: "en", modelName: "m")
        let current = Transcript(segments: [timedLine(0, "okay", start: 60)], language: "en", modelName: "m")
        let timed = TranscriptDiff(previous: previous, current: current)
        #expect(timed.changes.map(\.kind) == [.replaced])
        let untimed = TranscriptDiff(previous: transcript(["okay"]), current: Transcript(
            segments: [TranscriptSegment(id: 0, start: 60, end: 61, text: "okay")], language: "en", modelName: "m"
        ))
        #expect(untimed.changes.isEmpty)
    }

    @Test("two texts with no word in common pair up where both start a new line at about the same time")
    func differentTextsPairByLine() {
        let previous = Transcript(segments: [
            timedLine(0, "good morning everyone", start: 0),
            timedLine(1, "let us begin", start: 4),
            timedLine(2, "thank you", start: 9),
        ], language: "en", modelName: "m")
        let current = Transcript(segments: [
            timedLine(0, "buongiorno a tutti", start: 0.2),
            timedLine(1, "cominciamo", start: 4.3),
            timedLine(2, "grazie mille", start: 9.1),
        ], language: "it", modelName: "m")
        let diff = TranscriptDiff(previous: previous, current: current)
        #expect(diff.changes.count == 3)
        #expect(diff.changes.map { texts(diff.current, $0.current) } == [["buongiorno", "a", "tutti"], ["cominciamo"], ["grazie", "mille"]])
        #expect(diff.changes.map(\.start) == [0, 4, 9])
    }

    @Test("excerpts hold each change with a few words either side, and changes close together share one")
    func excerptsWithContext() {
        let base = (1...40).map { "w\($0)" }
        var changed = base
        changed[5] = "X"
        changed[8] = "Y"
        changed[30] = "Z"
        let diff = TranscriptDiff(previous: transcript([base.joined(separator: " ")]), current: transcript([changed.joined(separator: " ")]))
        #expect(diff.changes.count == 3)
        let excerpts = diff.excerpts(context: 2)
        #expect(excerpts.count == 2)
        #expect(excerpts[0].changes == 0..<2)
        #expect(excerpts[1].changes == 2..<3)
        #expect(excerpts[0].runs.first == .same(previous: 3..<5, current: 3..<5))
        #expect(excerpts[0].runs.last == .same(previous: 9..<11, current: 9..<11))
        #expect(excerpts.allSatisfy { $0.leadsIn && $0.trailsOff })
        let edge = TranscriptDiff(previous: transcript(["a b c"]), current: transcript(["z b c"])).excerpts(context: 2)
        #expect(edge.count == 1 && !edge[0].leadsIn && !edge[0].trailsOff)
    }

    @Test("Show All covers every word of both sides once, in excerpts that end at a line")
    func showAll() {
        let lines = (0..<30).map { line in (0..<10).map { "l\(line)w\($0)" }.joined(separator: " ") }
        var changedLines = lines
        changedLines[3] = "something else entirely"
        changedLines[20] += " extra"
        let diff = TranscriptDiff(previous: transcript(lines), current: transcript(changedLines))
        let excerpts = diff.excerptsShowingAll(wordsPerExcerpt: 50)
        var previousSeen: [Int] = []
        var currentSeen: [Int] = []
        for run in excerpts.flatMap(\.runs) {
            switch run {
            case .same(let p, let c):
                previousSeen += Array(p)
                currentSeen += Array(c)
            case .change(let id):
                previousSeen += Array(diff.changes[id].previous)
                currentSeen += Array(diff.changes[id].current)
            }
        }
        #expect(previousSeen == Array(0..<diff.previous.count))
        #expect(currentSeen == Array(0..<diff.current.count))
        #expect(excerpts.count > 3)
        #expect(excerpts.flatMap { Array($0.changes) } == Array(0..<diff.changes.count))
    }

    @Test("a two-hour transcript with one word in twelve changed stays within the alignment's bound and finds the edits")
    func longTranscriptWithinBound() {
        var generator = SplitMix(seed: 7)
        let vocabulary = (0..<3_000).map { "word\($0)" }
        var previousLines: [TranscriptSegment] = []
        var currentLines: [TranscriptSegment] = []
        var edits = 0
        var clock = 0.0
        for line in 0..<1_800 {
            var spoken: [String] = []
            var heard: [String] = []
            for _ in 0..<11 {
                let word = vocabulary[Int(generator.next() % 3_000)]
                spoken.append(word)
                switch generator.next() % 12 {
                case 0: edits += 1; heard.append(word + "x")
                case 1: edits += 1
                default: heard.append(word)
                }
            }
            previousLines.append(TranscriptSegment(id: line, start: clock, end: clock + 4, text: spoken.joined(separator: " ")))
            currentLines.append(TranscriptSegment(id: line, start: clock, end: clock + 4, text: heard.joined(separator: " ")))
            clock += 4
        }
        let previous = Transcript(segments: previousLines, language: "en", modelName: "m")
        let current = Transcript(segments: currentLines, language: "en", modelName: "m")
        let diff = TranscriptDiff(previous: previous, current: current)
        #expect(diff.previous.count == 19_800)
        #expect(diff.work <= TranscriptDiff.workLimit(previous: diff.previous.count, current: diff.current.count))
        let changedWords = diff.changes.reduce(0) { $0 + max($1.previous.count, $1.current.count) }
        #expect(changedWords >= edits && changedWords <= edits * 2, "\(changedWords) words changed for \(edits) edits")
    }

    @Test("a transcript read backwards, the worst order for the anchors, stays within the bound")
    func reversedWithinBound() {
        let words = (0..<6_000).map { "w\($0)" }
        let diff = TranscriptDiff(
            previous: transcript([words.joined(separator: " ")]),
            current: transcript([words.reversed().joined(separator: " ")])
        )
        #expect(diff.work <= TranscriptDiff.workLimit(previous: 6_000, current: 6_000))
        #expect(!diff.changes.isEmpty)
    }
}

/// A small seeded generator, so the long fixture is the same on every run.
private struct SplitMix {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
