import Foundation
import Testing
import ParolaCore

@Suite("Transcript text reconcile")
struct TranscriptTextReconcileTests {
    typealias Run = TranscriptTextRun

    private static func timed(_ id: Int, _ text: String, at start: Double, speaker: String? = "Ann") -> TranscriptSegment {
        let tokens = text.split(separator: " ").map(String.init)
        let words = tokens.enumerated().map { index, token in
            WordTiming(
                id: "\(id)-\(index)", word: token, start: start + Double(index), end: start + Double(index) + 0.9,
                probability: 0.9, speaker: speaker
            )
        }
        return TranscriptSegment(
            id: id, start: start, end: start + Double(tokens.count), text: text, speaker: speaker, words: words
        )
    }

    /// One paragraph: three segments with no pause between them.
    private static let paragraph = [
        timed(0, "one two three", at: 0),
        timed(1, "four five", at: 3),
        timed(2, "six seven.", at: 5),
    ]

    private static let oneVoice = TranscriptParagraphBuilder.Options(showsSpeakers: false)
    private static let twoVoices = TranscriptParagraphBuilder.Options(showsSpeakers: true)

    private static func layout(_ segments: [TranscriptSegment], _ options: TranscriptParagraphBuilder.Options) -> [[Int]] {
        TranscriptParagraphBuilder.paragraphs(segments: segments, options: options).map(\.segmentIDs)
    }

    @Test("a word typed inside a segment re-times it and marks the new word estimated")
    func typing() throws {
        let runs = [Run(segmentID: 0, text: "one too three", paragraph: 0), Run(segmentID: 1, text: " four five", paragraph: 0),
                    Run(segmentID: 2, text: " six seven.", paragraph: 0)]
        let outcome = try #require(TranscriptTextReconcile.apply(segments: Self.paragraph, runs: runs, layout: Self.oneVoice))
        let edited = outcome.segments[0]
        #expect(edited.text == "one too three")
        #expect(edited.words?.map(\.word) == ["one", "too", "three"])
        #expect(edited.words?.map { $0.estimated ?? false } == [false, true, false])
        #expect(outcome.remaps.isEmpty)
        #expect(outcome.retextedIDs == [0])
        #expect(Array(outcome.segments[1...]) == Array(Self.paragraph[1...]))
    }

    @Test("unchanged runs change nothing")
    func unchanged() {
        let runs = [Run(segmentID: 0, text: "one two three", paragraph: 0), Run(segmentID: 1, text: " four five", paragraph: 0),
                    Run(segmentID: 2, text: " six seven.", paragraph: 0)]
        #expect(TranscriptTextReconcile.apply(segments: Self.paragraph, runs: runs, layout: Self.oneVoice) == nil)
    }

    @Test("a delete across a boundary that leaves a space keeps both segments")
    func deleteAcrossBoundary() throws {
        let runs = [Run(segmentID: 0, text: "one two ", paragraph: 0), Run(segmentID: 1, text: " five", paragraph: 0),
                    Run(segmentID: 2, text: " six seven.", paragraph: 0)]
        let outcome = try #require(TranscriptTextReconcile.apply(segments: Self.paragraph, runs: runs, layout: Self.oneVoice))
        #expect(outcome.segments.map(\.text) == ["one two", "five", "six seven."])
        #expect(outcome.remaps.isEmpty)
        #expect(outcome.notices.isEmpty)
        #expect(outcome.retextedIDs == [0, 1])
    }

    @Test("a word left running across two segments merges them")
    func gluedWordMerges() throws {
        let runs = [Run(segmentID: 0, text: "one two thr", paragraph: 0), Run(segmentID: 1, text: "ive", paragraph: 0),
                    Run(segmentID: 2, text: " six seven.", paragraph: 0)]
        let outcome = try #require(TranscriptTextReconcile.apply(segments: Self.paragraph, runs: runs, layout: Self.oneVoice))
        #expect(outcome.segments.map(\.id) == [0, 2])
        #expect(outcome.segments[0].text == "one two thrive")
        #expect(outcome.segments[0].end == Self.paragraph[1].end)
        #expect(outcome.segments[0].words?.map(\.word) == ["one", "two", "thrive"])
        #expect(outcome.remaps == [.merge(id: 0, nextID: 1)])
        #expect(outcome.notices == [.merged([0, 1])])
        #expect(outcome.retextedIDs == [0])
    }

    @Test("a segment whose text is gone is deleted, whether it comes back empty or not at all")
    func emptiedSegmentDeletes() throws {
        let empty = [Run(segmentID: 0, text: "one two three", paragraph: 0), Run(segmentID: 1, text: "", paragraph: 0),
                     Run(segmentID: 2, text: " six seven.", paragraph: 0)]
        let missing = [Run(segmentID: 0, text: "one two three", paragraph: 0), Run(segmentID: 2, text: " six seven.", paragraph: 0)]
        for runs in [empty, missing] {
            let outcome = try #require(TranscriptTextReconcile.apply(segments: Self.paragraph, runs: runs, layout: Self.oneVoice))
            #expect(outcome.segments.map(\.id) == [0, 2])
            #expect(outcome.remaps == [.delete(id: 1)])
            #expect(outcome.notices.isEmpty)
        }
    }

    @Test("removing the break between two paragraphs of one speaker stores a suppressed break")
    func joinSameSpeaker() throws {
        let segments = [Self.timed(0, "one two.", at: 0), Self.timed(1, "three four.", at: 5)]
        #expect(Self.layout(segments, Self.twoVoices) == [[0], [1]])
        let runs = [Run(segmentID: 0, text: "one two.", paragraph: 0, speaker: "Ann"),
                    Run(segmentID: 1, text: " three four.", paragraph: 0, speaker: "Ann")]
        let outcome = try #require(TranscriptTextReconcile.apply(segments: segments, runs: runs, layout: Self.twoVoices))
        #expect(outcome.segments[1].paragraphBreak == false)
        #expect(Self.layout(outcome.segments, Self.twoVoices) == [[0, 1]])
    }

    @Test("removing the break between two speakers gives the joined segments the first speaker")
    func joinDifferentSpeakers() throws {
        let segments = [Self.timed(0, "one two.", at: 0, speaker: "Ann"), Self.timed(1, "three four.", at: 2, speaker: "Bo")]
        #expect(Self.layout(segments, Self.twoVoices) == [[0], [1]])
        let runs = [Run(segmentID: 0, text: "one two.", paragraph: 0, speaker: "Ann"),
                    Run(segmentID: 1, text: " three four.", paragraph: 0, speaker: "Bo")]
        let outcome = try #require(TranscriptTextReconcile.apply(segments: segments, runs: runs, layout: Self.twoVoices))
        #expect(outcome.segments[1].speaker == "Ann")
        #expect(outcome.segments[1].words?.allSatisfy { $0.speaker == "Ann" } == true)
        #expect(outcome.segments[1].paragraphBreak == nil)
        #expect(Self.layout(outcome.segments, Self.twoVoices) == [[0, 1]])
    }

    @Test("a segment with no speaker inside a turn keeps having none when its paragraph comes back unchanged")
    func unlabelledSegmentKeepsNoSpeaker() {
        let segments = [Self.timed(0, "one two", at: 0, speaker: "Ann"), Self.timed(1, "three four.", at: 2, speaker: nil),
                        Self.timed(2, "five six.", at: 4, speaker: "Bo")]
        #expect(Self.layout(segments, Self.twoVoices) == [[0, 1], [2]])
        let runs = [Run(segmentID: 0, text: "one two", paragraph: 0, speaker: "Ann"),
                    Run(segmentID: 1, text: " three four.", paragraph: 0, speaker: "Ann")]
        #expect(TranscriptTextReconcile.apply(segments: segments, runs: runs, layout: Self.twoVoices) == nil)
    }

    @Test("Return inside a timed segment splits it at the word's start and opens a paragraph")
    func returnSplitsTimed() throws {
        var segments = Self.paragraph
        segments[0].paragraphBreak = true
        let runs = [Run(segmentID: 0, text: "one", paragraph: 0), Run(segmentID: 0, text: "two three", paragraph: 1),
                    Run(segmentID: 1, text: " four five", paragraph: 1), Run(segmentID: 2, text: " six seven.", paragraph: 1)]
        let outcome = try #require(TranscriptTextReconcile.apply(segments: segments, runs: runs, layout: Self.oneVoice))
        let first = outcome.segments[0]
        let second = outcome.segments[1]
        #expect(first.text == "one")
        #expect(second.text == "two three")
        #expect(second.start == Self.paragraph[0].words?[1].start)
        #expect(first.end == second.start)
        #expect(first.paragraphBreak == true)
        #expect(second.paragraphBreak == true)
        #expect(second.words?.map(\.word) == ["two", "three"])
        #expect(outcome.remaps == [.split(id: 0, firstID: first.id)])
        #expect(outcome.retextedIDs.isEmpty)
        #expect(Self.layout(outcome.segments, Self.oneVoice) == [[first.id], [second.id, 1, 2]])
    }

    @Test("Return inside an untimed segment splits it by characters")
    func returnSplitsUntimed() throws {
        let segments = [TranscriptSegment(id: 0, start: 0, end: 10, text: "alpha beta", speaker: nil)]
        let runs = [Run(segmentID: 0, text: "alpha", paragraph: 0), Run(segmentID: 0, text: "beta", paragraph: 1)]
        let outcome = try #require(TranscriptTextReconcile.apply(segments: segments, runs: runs, layout: Self.oneVoice))
        #expect(outcome.segments.map(\.text) == ["alpha", "beta"])
        #expect(outcome.segments[0].end == 5)
        #expect(outcome.segments[1].start == 5)
        #expect(outcome.segments[1].paragraphBreak == true)
        #expect(outcome.segments.allSatisfy { $0.words == nil })
    }

    @Test("Return at a segment edge only stores a break")
    func returnAtEdge() throws {
        let runs = [Run(segmentID: 0, text: "one two three", paragraph: 0), Run(segmentID: 1, text: " ", paragraph: 0),
                    Run(segmentID: 1, text: "four five", paragraph: 1), Run(segmentID: 2, text: " six seven.", paragraph: 1)]
        let outcome = try #require(TranscriptTextReconcile.apply(segments: Self.paragraph, runs: runs, layout: Self.oneVoice))
        #expect(outcome.segments.map(\.id) == [0, 1, 2])
        #expect(outcome.segments.map(\.text) == Self.paragraph.map(\.text))
        #expect(outcome.segments[1].paragraphBreak == true)
        #expect(outcome.remaps.isEmpty)
        #expect(Self.layout(outcome.segments, Self.oneVoice) == [[0], [1, 2]])
    }

    @Test("a pasted newline acts as Return")
    func pastedNewline() throws {
        let runs = [Run(segmentID: 0, text: "one two pasted\nlines three", paragraph: 0),
                    Run(segmentID: 1, text: " four five", paragraph: 0), Run(segmentID: 2, text: " six seven.", paragraph: 0)]
        let outcome = try #require(TranscriptTextReconcile.apply(segments: Self.paragraph, runs: runs, layout: Self.oneVoice))
        #expect(outcome.segments.map(\.text) == ["one two pasted", "lines three", "four five", "six seven."])
        #expect(outcome.segments[1].paragraphBreak == true)
        #expect(outcome.segments[0].words?.last?.estimated == true)
        #expect(outcome.segments[1].words?.first?.estimated == true)
        #expect(outcome.retextedIDs == Set(outcome.segments[0...1].map(\.id)))
        #expect(Self.layout(outcome.segments, Self.oneVoice).count == 2)
    }

    @Test("deleting a segment does not open a paragraph across the gap it leaves")
    func deleteKeepsParagraph() throws {
        let segments = [Self.timed(0, "one two", at: 0), Self.timed(1, "three four five six seven eight nine", at: 2),
                        Self.timed(2, "ten.", at: 9), Self.timed(3, "later.", at: 20)]
        #expect(Self.layout(segments, Self.oneVoice) == [[0, 1, 2], [3]])
        let runs = [Run(segmentID: 0, text: "one two ", paragraph: 0), Run(segmentID: 1, text: "", paragraph: 0),
                    Run(segmentID: 2, text: "ten.", paragraph: 0)]
        let outcome = try #require(TranscriptTextReconcile.apply(segments: segments, runs: runs, layout: Self.oneVoice))
        #expect(outcome.segments.map(\.id) == [0, 2, 3])
        #expect(outcome.segments[1].paragraphBreak == false)
        #expect(Self.layout(outcome.segments, Self.oneVoice) == [[0, 2], [3]])
    }

    private static let long: [TranscriptSegment] = (0..<120).map { id in
        let start = Double(id) * 3 + Double(id / 7) * 4
        let text = id % 3 == 0 ? "word \(id) and more." : "word \(id) goes on"
        return timed(id, text, at: start, speaker: (id / 5).isMultiple(of: 2) ? "Ann" : "Bo")
    }

    private static func runs(_ paragraphs: [[Int]], in segments: [TranscriptSegment], numbering from: Int = 0) -> [Run] {
        let byID = Dictionary(uniqueKeysWithValues: segments.map { ($0.id, $0) })
        return paragraphs.enumerated().flatMap { offset, ids in
            ids.enumerated().map { index, id in
                Run(segmentID: id, text: (index > 0 ? " " : "") + (byID[id]?.text ?? ""), paragraph: from + offset,
                    speaker: byID[ids[0]]?.speaker)
            }
        }
    }

    private static func resume(at index: Int, in segments: [TranscriptSegment], _ options: TranscriptParagraphBuilder.Options) -> TranscriptTextReconcile.Resume {
        var walker = TranscriptParagraphBuilder.Walker(options: options)
        for segment in segments[..<index] { _ = walker.next(segment) }
        return TranscriptTextReconcile.Resume(index: index, walker: walker)
    }

    @Test("a reconcile resumed at the edited paragraph gives what one from the first segment gives", arguments: [false, true])
    func resumed(showsSpeakers: Bool) throws {
        let options = TranscriptParagraphBuilder.Options(showsSpeakers: showsSpeakers)
        let segments = Self.long
        let paragraphs = Self.layout(segments, options)
        try #require(paragraphs.count > 12)
        let k = paragraphs.count / 2
        let first = try #require(segments.firstIndex { $0.id == paragraphs[k][0] })
        var typed = Self.runs([paragraphs[k]], in: segments)
        typed[0].text += " extra"
        var split = Self.runs([paragraphs[k]], in: segments)
        let cut = split.removeFirst()
        split.insert(contentsOf: [Run(segmentID: cut.segmentID, text: "word", paragraph: 0, speaker: cut.speaker),
                                  Run(segmentID: cut.segmentID, text: String(cut.text.dropFirst(5)), paragraph: 1, speaker: cut.speaker)], at: 0)
        split = split.enumerated().map { index, run in
            var run = run
            if index > 1 { run.paragraph = 1 }
            return run
        }
        let joined = Self.runs([paragraphs[k] + paragraphs[k + 1]], in: segments)
        let emptied = paragraphs[k].map { Run(segmentID: $0, text: "", paragraph: 0) } + Self.runs([paragraphs[k + 1]], in: segments, numbering: 0)
        for runs in [typed, split, joined, emptied] {
            let whole = TranscriptTextReconcile.apply(segments: segments, runs: runs, layout: options)
            let resumed = TranscriptTextReconcile.apply(
                segments: segments, runs: runs, layout: options, resume: Self.resume(at: first, in: segments, options)
            )
            #expect(whole != nil)
            #expect(resumed == whole)
        }
        let late = Self.resume(at: first + 3, in: segments, options)
        let fallback = TranscriptTextReconcile.apply(segments: segments, runs: joined, layout: options, resume: late)
        #expect(fallback == TranscriptTextReconcile.apply(segments: segments, runs: joined, layout: options))
    }
}
