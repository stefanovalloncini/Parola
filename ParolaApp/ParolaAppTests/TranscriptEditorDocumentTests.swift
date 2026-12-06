import AppKit
import ParolaCore
import Testing
@testable import Parola

@Suite("Transcript editor document")
struct TranscriptEditorDocumentTests {
    private static let style = TranscriptEditorStyle(
        font: .systemFont(ofSize: 17), leading: 5, textColor: .black,
        labelFont: .systemFont(ofSize: 13, weight: .medium), chapterFont: .systemFont(ofSize: 20, weight: .semibold),
        timeFont: .systemFont(ofSize: 12), timestampsShown: true
    )

    private static func segment(_ id: Int, _ text: String, at start: Double, _ speaker: String? = nil, timed: Bool = true) -> TranscriptSegment {
        let tokens = text.split(separator: " ").map(String.init)
        let words = timed ? tokens.enumerated().map { index, token in
            WordTiming(id: "\(id)-\(index)", word: token, start: start + Double(index) * 0.4, end: start + Double(index) * 0.4 + 0.3,
                       probability: 0.9, speaker: speaker)
        } : nil
        return TranscriptSegment(id: id, start: start, end: start + Double(tokens.count) * 0.4, text: text, speaker: speaker, words: words)
    }

    private static let twoVoices = [
        segment(0, "Hello there", at: 0, "Ann"),
        segment(1, " and welcome. ", at: 1, nil),
        segment(2, "Thanks.", at: 2, "Bo"),
        segment(3, "   ", at: 2.5, "Bo"),
        segment(4, "After a long pause.", at: 9, "Bo"),
        segment(5, "Back to me.", at: 10, "Ann"),
    ]

    private static let oneVoice = [
        segment(0, "First line.", at: 0, timed: false),
        segment(1, "Second line", at: 1, timed: false),
        segment(2, "after a gap.", at: 8, timed: false),
        segment(3, "Last one.", at: 9, timed: false),
    ]

    private static func built(
        _ segments: [TranscriptSegment], _ options: TranscriptParagraphBuilder.Options,
        openings: [TranscriptSegment.ID: [Chapter.ID]] = [:]
    ) -> ([TranscriptEditorParagraph], NSAttributedString) {
        let paragraphs = TranscriptEditorDocument.paragraphs(segments: segments, options: options, chapterOpenings: openings)
        return (paragraphs, TranscriptEditorDocument.attributed(paragraphs, style: style))
    }

    @Test("one paragraph per built paragraph, segments joined by one space, the ids on each segment, its space and the newline")
    func storageLayout() throws {
        let options = TranscriptParagraphBuilder.Options(showsSpeakers: true)
        let (paragraphs, text) = Self.built(Self.twoVoices, options)
        #expect(paragraphs.map { $0.pieces.map(\.id) }
            == TranscriptParagraphBuilder.paragraphs(segments: Self.twoVoices, options: options).map(\.segmentIDs))
        #expect(text.string == "Hello there and welcome.\nThanks.\nAfter a long pause.\nBack to me.\n")
        let string = text.string as NSString
        let space = string.range(of: " and").location
        #expect(text.attribute(.parolaSegment, at: space, effectiveRange: nil) as? Int == 1)
        #expect(text.attribute(.parolaSegment, at: space - 1, effectiveRange: nil) as? Int == 0)
        #expect(text.attribute(.parolaSegment, at: string.range(of: "\n").location, effectiveRange: nil) as? Int == 1)
        #expect(text.attribute(.parolaSpeaker, at: space, effectiveRange: nil) as? String == "Ann")
        let pause = string.range(of: "After").location
        #expect(text.attribute(.parolaSpeaker, at: pause, effectiveRange: nil) as? String == "Bo")
        #expect(text.attribute(.parolaTurnStart, at: pause, effectiveRange: nil) as? Double == 9)
        #expect(text.attribute(.parolaHeading, at: pause, effectiveRange: nil) == nil)
        let mark = try #require(text.attribute(.parolaHeading, at: string.range(of: "Thanks").location, effectiveRange: nil)
            as? TranscriptEditorHeadingMark)
        #expect(mark.label == "Bo" && mark.showsLine)
        let headed = try #require(text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        let paused = try #require(text.attribute(.paragraphStyle, at: pause, effectiveRange: nil) as? NSParagraphStyle)
        #expect(headed.paragraphSpacingBefore > paused.paragraphSpacingBefore)
        #expect(paused.paragraphSpacingBefore == Self.style.textLine + Self.style.leading)
    }

    @Test("a chapter's ids ride on the paragraph it opens; a one-voice paragraph's heading is its time alone")
    func headings() throws {
        let options = TranscriptParagraphBuilder.Options(showsSpeakers: false, chapterOpenings: [3])
        let (paragraphs, text) = Self.built(Self.oneVoice, options, openings: [3: ["c1"]])
        #expect(paragraphs.last?.chapterIDs == ["c1"])
        let string = text.string as NSString
        let mark = try #require(text.attribute(.parolaHeading, at: string.range(of: "Last").location, effectiveRange: nil)
            as? TranscriptEditorHeadingMark)
        #expect(mark.chapterIDs == ["c1"] && mark.label == nil)
        #expect(text.attribute(.parolaSpeaker, at: 0, effectiveRange: nil) == nil)
    }

    @Test("reading the built text back changes nothing", arguments: [true, false])
    func roundTrip(twoVoices: Bool) {
        let segments = twoVoices ? Self.twoVoices : Self.oneVoice
        let options = TranscriptParagraphBuilder.Options(
            showsSpeakers: twoVoices, chapterOpenings: twoVoices ? [] : [3]
        )
        let (_, text) = Self.built(segments, options, openings: twoVoices ? [:] : [3: ["c1"]])
        let runs = TranscriptEditorDocument.runs(of: text)
        #expect(Set(runs.map(\.segmentID)) == Set(segments.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.map(\.id)))
        #expect(TranscriptTextReconcile.apply(segments: segments, runs: runs, layout: options) == nil)
    }

    @Test("an edit read back from the text reaches the reconcile as typed")
    func editReadBack() throws {
        let options = TranscriptParagraphBuilder.Options(showsSpeakers: true)
        let (_, built) = Self.built(Self.twoVoices, options)
        let text = NSMutableAttributedString(attributedString: built)
        let at = (text.string as NSString).range(of: "welcome")
        text.replaceCharacters(in: at, with: NSAttributedString(string: "goodbye", attributes: text.attributes(at: at.location, effectiveRange: nil)))
        let outcome = try #require(TranscriptTextReconcile.apply(
            segments: Self.twoVoices, runs: TranscriptEditorDocument.runs(of: text), layout: options
        ))
        let edited = outcome.segments.first { $0.id == 1 }?.text.trimmingCharacters(in: .whitespaces)
        #expect(edited == "and goodbye.")
        #expect(outcome.retextedIDs == [1])
    }

    @Test("each segment's range in the table holds its text, after the space that joins it")
    func segmentRanges() {
        let (paragraphs, text) = Self.built(Self.twoVoices, TranscriptParagraphBuilder.Options(showsSpeakers: true))
        let ranges = TranscriptEditorDocument.segmentRanges(paragraphs)
        let string = text.string as NSString
        #expect(ranges.count == 5)
        for paragraph in paragraphs {
            for (index, piece) in paragraph.pieces.enumerated() {
                let range = ranges[piece.id] ?? NSRange(location: NSNotFound, length: 0)
                #expect(string.substring(with: range) == (index > 0 ? " " : "") + piece.text)
                #expect(text.attribute(.parolaSegment, at: range.location, effectiveRange: nil) as? Int == piece.id)
            }
        }
        #expect(TranscriptEditorDocument.paragraphStarts(paragraphs).last == text.length)
    }

    @Test("Find matches, counted in the stored text, land on the same words in the editor's text")
    func findRanges() {
        let segments = [
            Self.segment(0, "Hello there.", at: 0, "Ann"),
            Self.segment(1, "  Thanks for coming.", at: 1, "Ann"),
            Self.segment(2, "Glad to be here.", at: 3, "Bo"),
        ]
        let paragraphs = TranscriptEditorDocument.paragraphs(segments: segments, options: .init(showsSpeakers: true))
        let string = TranscriptEditorDocument.attributed(paragraphs, style: Self.style).string as NSString
        let raw = segments[1].text as NSString
        let forMatch = TranscriptMatch(segmentID: 1, range: raw.range(of: "for").location..<NSMaxRange(raw.range(of: "for")))
        let here = TranscriptMatch(segmentID: 2, range: 11..<15)
        let stale = TranscriptMatch(segmentID: 2, range: 14..<40)
        let mapped = TranscriptEditorDocument.matchRanges(
            [forMatch, here, stale], segments: TranscriptEditorController.index(segments),
            ranges: { TranscriptEditorDocument.segmentRanges(paragraphs)[$0] }
        )
        #expect(mapped.map(\.id) == [forMatch.id, here.id])
        #expect(mapped.map { string.substring(with: $0.range) } == ["for", "here"])
        #expect(mapped.first?.range.location == string.range(of: "for").location)
    }

    @Test("estimated words make one underlined run each, or the whole segment when the words do not line up")
    func estimatedRuns() {
        func words(_ flags: [Bool]) -> [WordTiming] {
            flags.enumerated().map { WordTiming(id: "\($0.offset)", word: "w", start: 0, end: 1, probability: 1, estimated: $0.element ? true : nil) }
        }
        let text = "It moves every year."
        #expect(TranscriptEditorDocument.estimatedRuns(in: text, words: words([false, false, true, true])) == [NSRange(location: 9, length: 11)])
        #expect(TranscriptEditorDocument.estimatedRuns(in: text, words: words([true, false, false, true])) == [
            NSRange(location: 0, length: 2), NSRange(location: 15, length: 5),
        ])
        #expect(TranscriptEditorDocument.estimatedRuns(in: text, words: words([true, true])) == [NSRange(location: 0, length: 20)])
        #expect(TranscriptEditorDocument.estimatedRuns(in: text, words: words([true, false])).isEmpty)
    }

    private static func runs(_ paragraphs: ArraySlice<TranscriptEditorParagraph>, numbered: (Int) -> Int = { $0 }) -> [TranscriptTextRun] {
        paragraphs.enumerated().flatMap { offset, paragraph in
            paragraph.pieces.enumerated().map { index, piece in
                TranscriptTextRun(segmentID: piece.id, text: (index > 0 ? " " : "") + piece.text, paragraph: numbered(offset), speaker: paragraph.speaker)
            }
        }
    }

    @Test("laying out again around an edit gives what a full layout gives", arguments: [false, true])
    func relaid(showsSpeakers: Bool) throws {
        let options = TranscriptParagraphBuilder.Options(showsSpeakers: showsSpeakers)
        let segments = TranscriptEditorSpeedTests.twoHours(count: 160)
        let old = TranscriptEditorDocument.layout(segments: segments, options: options)
        let k = old.paragraphs.count / 2
        try #require(old.paragraphs.count > 8)
        var typed = Self.runs(old.paragraphs[k...k])
        typed[0].text += " extra"
        var split = Self.runs(old.paragraphs[k...k], numbered: { _ in 1 })
        let first = split.removeFirst()
        let cut = first.text.firstIndex(of: " ") ?? first.text.endIndex
        split.insert(contentsOf: [
            TranscriptTextRun(segmentID: first.segmentID, text: String(first.text[..<cut]), paragraph: 0, speaker: first.speaker),
            TranscriptTextRun(segmentID: first.segmentID, text: String(first.text[cut...]), paragraph: 1, speaker: first.speaker),
        ], at: 0)
        let joined = Self.runs(old.paragraphs[k...(k + 1)], numbered: { _ in 0 })
        let emptied = old.paragraphs[k].pieces.map { TranscriptTextRun(segmentID: $0.id, text: "", paragraph: 0) }
            + Self.runs(old.paragraphs[(k + 1)...(k + 1)])
        for (runs, span) in [(typed, k...k), (split, k...k), (joined, k...(k + 1)), (emptied, k...(k + 1))] {
            let outcome = try #require(TranscriptTextReconcile.apply(segments: segments, runs: runs, layout: options))
            let full = TranscriptEditorDocument.layout(segments: outcome.segments, options: options)
            let relaid = try #require(TranscriptEditorDocument.relaid(
                old, from: segments, to: outcome.segments, span: span, options: options, chapterOpenings: [:]
            ))
            #expect(relaid.layout.paragraphs == full.paragraphs)
            #expect(relaid.layout.cursors == full.cursors)
            #expect(relaid.old.upperBound < old.paragraphs.count)
        }
    }
}

@Suite("Transcript editor patch")
struct TranscriptEditorPatchTests {
    typealias Hunk = TranscriptEditorPatch.Hunk

    @Test("equal paragraphs give no hunks")
    func nothing() {
        #expect(TranscriptEditorPatch.hunks(from: ["a", "b"], to: ["a", "b"]).isEmpty)
    }

    @Test("a changed, an added and a removed paragraph each give their own hunk, the rest untouched")
    func scattered() {
        let hunks = TranscriptEditorPatch.hunks(from: ["a", "b", "c", "d", "e"], to: ["a", "B", "c", "x", "d"])
        #expect(hunks == [Hunk(old: 1..<2, new: 1..<2), Hunk(old: 3..<3, new: 3..<4), Hunk(old: 4..<5, new: 5..<5)])
    }

    @Test("replacing the hunks' ranges with their new paragraphs, from the end, gives the new text")
    func replacementsRebuildTheText() {
        let style = TranscriptEditorStyle(
            font: .systemFont(ofSize: 17), leading: 5, textColor: .black, labelFont: .systemFont(ofSize: 13),
            chapterFont: .systemFont(ofSize: 20), timeFont: .systemFont(ofSize: 12), timestampsShown: true
        )
        func paragraph(_ ids: [Int], _ texts: [String], speaker: String) -> TranscriptEditorParagraph {
            TranscriptEditorParagraph(
                opening: .turn, pieces: zip(ids, texts).map { .init(id: $0, text: $1) }, speaker: speaker, start: Double(ids[0]),
                heading: .init(label: speaker), chapterIDs: []
            )
        }
        let old = [paragraph([0, 1], ["one", "two"], speaker: "A"), paragraph([2], ["three"], speaker: "B"),
                   paragraph([3], ["four"], speaker: "A"), paragraph([4], ["five"], speaker: "B")]
        let new = [old[0], paragraph([2], ["three!"], speaker: "B"), old[2], paragraph([5], ["six"], speaker: "A"), old[3]]
        let hunks = TranscriptEditorPatch.hunks(from: old, to: new)
        let oldStarts = TranscriptEditorDocument.paragraphStarts(old)
        let text = NSMutableAttributedString(attributedString: TranscriptEditorDocument.attributed(old, style: style))
        for replacement in TranscriptEditorPatch.replacements(hunks, oldStarts: oldStarts).reversed() {
            text.replaceCharacters(in: replacement.range, with: TranscriptEditorDocument.attributed(new[replacement.paragraphs], style: style))
        }
        #expect(text.isEqual(to: TranscriptEditorDocument.attributed(new, style: style)))
        let newStarts = TranscriptEditorDocument.paragraphStarts(new)
        #expect(TranscriptEditorPatch.mapped(2, through: hunks, oldStarts: oldStarts, newStarts: newStarts) == 2)
        #expect(TranscriptEditorPatch.mapped(oldStarts[1] + 2, through: hunks, oldStarts: oldStarts, newStarts: newStarts) == newStarts[1])
        #expect(TranscriptEditorPatch.mapped(oldStarts[2] + 1, through: hunks, oldStarts: oldStarts, newStarts: newStarts) == newStarts[2] + 1)
        #expect(TranscriptEditorPatch.mapped(oldStarts[3] + 1, through: hunks, oldStarts: oldStarts, newStarts: newStarts) == newStarts[4] + 1)
    }
}
