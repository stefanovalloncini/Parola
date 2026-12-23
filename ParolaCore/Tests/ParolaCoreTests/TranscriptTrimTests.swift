import Foundation
import Testing
@testable import ParolaCore

@Suite("Transcript trim")
struct TranscriptTrimTests {
    private static func word(_ segment: Int, _ index: Int, _ text: String, _ start: Double, _ end: Double) -> WordTiming {
        WordTiming(id: "\(segment)-\(index)", word: text, start: start, end: end, probability: 1)
    }

    private static func plan(_ ranges: [Range<Double>], duration: Double = 20) throws -> TrimPlan {
        try #require(TrimPlan(removing: ranges, duration: duration, sampleRate: 1_000))
    }

    @Test("a word whose middle is cut goes; one half in a cut keeps its kept part")
    func wordHalfInACut() throws {
        let transcript = Transcript(segments: [
            TranscriptSegment(id: 4, start: 1, end: 5, text: "alfa beta gamma", words: [
                Self.word(4, 0, "alfa", 1.0, 2.1),
                Self.word(4, 1, "beta", 1.8, 2.6),
                Self.word(4, 2, "gamma", 3.9, 4.5),
            ]),
        ], language: "it", modelName: "m", durationSeconds: 20)

        let result = TranscriptTrim.apply(try Self.plan([2..<4]), to: transcript)

        let segment = try #require(result.transcript.segments.first)
        #expect(segment.text == "alfa gamma")
        #expect(segment.words?.map(\.word) == ["alfa", "gamma"])
        #expect(segment.words?.map(\.id) == ["4-0", "4-1"])
        #expect(segment.words?.map(\.start) == [1.0, 2.0])
        #expect(segment.words?.map(\.end) == [2.0, 2.5])
        #expect(segment.start == 1 && segment.end == 3)
        #expect(result.retexted == [4])
        #expect(result.dropped.isEmpty)
        #expect(result.touchedSpeech)
        #expect(result.transcript.durationSeconds == 18)
    }

    @Test("a cut through a Japanese line adds no space, and one through an elision keeps the words apart")
    func cutKeepsTheLineAsWritten() throws {
        func trimmed(_ text: String, _ words: [String]) throws -> String? {
            let timings = words.enumerated().map { Self.word(0, $0, $1, Double($0) * 2 + 1, Double($0) * 2 + 2) }
            let transcript = Transcript(
                segments: [TranscriptSegment(id: 0, start: 1, end: 10, text: text, words: timings)],
                language: "ja", modelName: "m", durationSeconds: 20
            )
            return TranscriptTrim.apply(try Self.plan([2.5..<4.5]), to: transcript).transcript.segments.first?.text
        }
        #expect(try trimmed("今日はいい天気", ["今日", "は", "いい", "天気"]) == "今日いい天気")
        #expect(try trimmed("l'altro giorno", ["l", "'altro", "giorno"]) == "l giorno")
    }

    @Test("a line with every word cut goes; a line in silence that loses nothing keeps its text")
    func droppedAndUntouched() throws {
        let transcript = Transcript(segments: [
            TranscriptSegment(id: 0, start: 0, end: 2, text: "uno due", words: [
                Self.word(0, 0, "uno", 0.2, 0.8), Self.word(0, 1, "due", 1.0, 1.6),
            ]),
            TranscriptSegment(id: 1, start: 5, end: 9, text: "tre quattro", words: [
                Self.word(1, 0, "tre", 5.5, 6), Self.word(1, 1, "quattro", 8.25, 8.75),
            ]),
        ], language: "it", modelName: "m", durationSeconds: 20)

        let result = TranscriptTrim.apply(try Self.plan([0..<2, 6.5..<8]), to: transcript)

        #expect(result.dropped == [0])
        #expect(result.retexted.isEmpty)
        let kept = try #require(result.transcript.segments.first)
        #expect(result.transcript.segments.count == 1)
        #expect(kept.id == 1 && kept.text == "tre quattro")
        #expect(kept.start == 3 && kept.end == 5.5)
        #expect(kept.words?.map(\.start) == [3.5, 4.75])
    }

    @Test("a cut of silence alone marks nothing; a cut of words marks the summary, action items and chat there are")
    func staleMarks() throws {
        var transcript = Transcript(segments: [
            TranscriptSegment(id: 0, start: 1, end: 3, text: "uno due", words: [
                Self.word(0, 0, "uno", 1, 1.5), Self.word(0, 1, "due", 2, 2.5),
            ]),
        ], language: "it", modelName: "m", durationSeconds: 20)
        transcript.summary = Summary(text: "Un riassunto.")
        transcript.chatHistory = [ChatMessage(role: .user, text: "Ciao?")]

        let silence = TranscriptTrim.apply(try Self.plan([5..<10]), to: transcript)
        #expect(!silence.touchedSpeech)
        #expect(silence.transcript.staleAfterTrim == nil)

        let words = TranscriptTrim.apply(try Self.plan([1.9..<2.8]), to: transcript)
        #expect(words.touchedSpeech)
        #expect(words.transcript.staleAfterTrim == [.summary, .chat])
        #expect(words.transcript.summary?.text == "Un riassunto.")

        var cleared = words.transcript
        cleared.clearStaleAfterTrim(.summary)
        #expect(cleared.staleAfterTrim == [.chat])
        cleared.clearStaleAfterTrim(.chat)
        #expect(cleared.staleAfterTrim == nil)
    }

    @Test("a chapter wholly in a cut goes; one whose start is cut starts at the join; ids stay")
    func chapters() throws {
        var transcript = Transcript(segments: [], language: "it", modelName: "m", durationSeconds: 20)
        transcript.chapters = [
            Chapter(id: "a", title: "A", start: 0),
            Chapter(id: "b", title: "B", start: 2.5),
            Chapter(id: "c", title: "C", start: 3),
            Chapter(id: "d", title: "D", start: 5),
        ]
        transcript.summary = Summary(text: "S", chapters: transcript.chapters ?? [])

        let result = TranscriptTrim.apply(try Self.plan([2..<4]), to: transcript)

        let expected = [
            Chapter(id: "a", title: "A", start: 0),
            Chapter(id: "c", title: "C", start: 2),
            Chapter(id: "d", title: "D", start: 3),
        ]
        #expect(result.transcript.chapters == expected)
        #expect(result.transcript.summary?.chapters == expected)
        let impact = TrimImpact(plan: try Self.plan([2..<4]), transcript: transcript, flags: [])
        #expect(impact.chapters == 1)
        #expect(impact.lines == 0)
        #expect(impact.removedSeconds == 2)
    }

    @Test("a speaker's turn across a middle cut stays one line and one turn")
    func turnAcrossAMiddleCut() throws {
        let transcript = Transcript(segments: [
            TranscriptSegment(id: 0, start: 0, end: 1, text: "Ciao.", speaker: "B"),
            TranscriptSegment(id: 1, start: 1, end: 6, text: "uno due tre quattro", speaker: "A", words: [
                Self.word(1, 0, "uno", 1, 2), Self.word(1, 1, "due", 2.5, 3),
                Self.word(1, 2, "tre", 4.5, 5), Self.word(1, 3, "quattro", 5.2, 5.8),
            ]),
            TranscriptSegment(id: 2, start: 6, end: 8, text: "Sì.", speaker: "B"),
        ], language: "it", modelName: "m", durationSeconds: 20)

        let result = TranscriptTrim.apply(try Self.plan([2.2..<4.2]), to: transcript)

        #expect(result.transcript.segments.map(\.id) == [0, 1, 2])
        let turn = result.transcript.segments[1]
        #expect(turn.text == "uno tre quattro")
        #expect(turn.start == 1 && turn.end == 4)
        let spans = SpeakerTimeline.spans(of: result.transcript.segments)
        #expect(spans.map(\.speaker) == ["B", "A", "B"])
    }

    @Test("a line whose text was edited keeps it whole while its middle survives, and goes when it doesn't")
    func editedText() throws {
        let transcript = Transcript(segments: [
            TranscriptSegment(id: 0, start: 0, end: 4, text: "Uno, due e tre.", words: [
                Self.word(0, 0, "uno", 0.2, 0.8), Self.word(0, 1, "due", 1.2, 1.8), Self.word(0, 2, "tre", 3, 3.6),
            ]),
            TranscriptSegment(id: 1, start: 10, end: 12, text: "Detto a mano.", words: [
                Self.word(1, 0, "Detto", 10.1, 10.5), Self.word(1, 1, "così", 11.4, 11.9),
            ]),
        ], language: "it", modelName: "m", durationSeconds: 20)

        let result = TranscriptTrim.apply(try Self.plan([1..<2, 10.8..<12]), to: transcript)

        let kept = try #require(result.transcript.segments.first)
        #expect(result.transcript.segments.count == 1)
        #expect(kept.text == "Uno, due e tre.")
        #expect(kept.words?.map(\.word) == ["uno", "tre"])
        #expect(kept.start == 0 && kept.end == 3)
        #expect(result.dropped == [1])
        #expect(result.retexted.isEmpty)
        #expect(result.touchedSpeech)
    }

    @Test("a line without words stays when its middle survives, clipped, and goes when it doesn't")
    func linesWithoutWords() throws {
        let transcript = Transcript(segments: [
            TranscriptSegment(id: 0, start: 0, end: 4, text: "Prima."),
            TranscriptSegment(id: 1, start: 4, end: 6, text: "Seconda."),
        ], language: "it", modelName: "m", durationSeconds: 20)

        let result = TranscriptTrim.apply(try Self.plan([3..<6]), to: transcript)

        #expect(result.transcript.segments.map(\.id) == [0])
        #expect(result.transcript.segments.first?.end == 3)
        #expect(result.dropped == [1])
    }

    @Test("translations lose the lines that went and the lines rebuilt; the rest stay")
    func translations() throws {
        var transcript = Transcript(segments: [
            TranscriptSegment(id: 0, start: 0, end: 1, text: "uno", words: [Self.word(0, 0, "uno", 0.1, 0.9)]),
            TranscriptSegment(id: 1, start: 2, end: 4, text: "due tre", words: [
                Self.word(1, 0, "due", 2, 2.5), Self.word(1, 1, "tre", 3.2, 3.8),
            ]),
            TranscriptSegment(id: 2, start: 5, end: 6, text: "quattro", words: [Self.word(2, 0, "quattro", 5, 5.8)]),
        ], language: "it", modelName: "m", durationSeconds: 20)
        let date = Date(timeIntervalSince1970: 1_000)
        transcript.translation = TranscriptTranslation(
            targetLanguage: "en", segments: [0: "one", 1: "two three", 2: "four"], createdAt: date, provider: "p"
        )
        transcript.otherTranslations = [
            TranscriptTranslation(targetLanguage: "fr", segments: [0: "un", 1: "deux trois", 2: "quatre"], createdAt: date, provider: "p"),
        ]

        let result = TranscriptTrim.apply(try Self.plan([0..<1.5, 3..<4]), to: transcript)

        #expect(result.dropped == [0])
        #expect(result.retexted == [1])
        #expect(result.transcript.translation?.segments == [2: "four"])
        #expect(result.transcript.otherTranslations?.first?.segments == [2: "quatre"])
    }

    @Test("flags at a cut's start go, at its end they land on the join, and after it they move back")
    func flagsAtBoundaries() throws {
        let plan = try Self.plan([2..<4])
        let ids = (0..<5).map { _ in UUID() }
        let flags = [
            EntryFlag(id: ids[0], time: 1.5, label: "before"),
            EntryFlag(id: ids[1], time: 2),
            EntryFlag(id: ids[2], time: 3),
            EntryFlag(id: ids[3], time: 4, label: "end"),
            EntryFlag(id: ids[4], time: 9),
        ]

        let mapped = TranscriptTrim.flags(flags, plan: plan)

        #expect(mapped == [
            EntryFlag(id: ids[0], time: 1.5, label: "before"),
            EntryFlag(id: ids[3], time: 2, label: "end"),
            EntryFlag(id: ids[4], time: 7),
        ])
        #expect(TranscriptTrim.markers([1.5, 2, 3, 4, 9], plan: plan) == [1.5, 2, 7])
        let transcript = Transcript(segments: [], language: "it", modelName: "m", durationSeconds: 20)
        #expect(TrimImpact(plan: plan, transcript: transcript, flags: flags).flags == 2)
    }

    @Test("a timecode moves by a cut at the start, stays with one at the end, and goes with one in the middle")
    func timecode() throws {
        var transcript = Transcript(segments: [], language: "it", modelName: "m", durationSeconds: 20)
        transcript.mediaTimecode = 3_600

        #expect(TranscriptTrim.apply(try Self.plan([0..<2.5, 18..<20]), to: transcript).transcript.mediaTimecode == 3_602.5)
        #expect(TranscriptTrim.apply(try Self.plan([18..<20]), to: transcript).transcript.mediaTimecode == 3_600)
        #expect(TranscriptTrim.apply(try Self.plan([0..<1, 5..<6]), to: transcript).transcript.mediaTimecode == nil)
    }

    @Test("the manifest keeps favorites and notes of the lines left, the speakers still heard, and flags on the new time")
    func manifest() throws {
        let transcript = Transcript(segments: [
            TranscriptSegment(id: 0, start: 0, end: 1, text: "uno", speaker: "A"),
            TranscriptSegment(id: 1, start: 2, end: 3, text: "due", speaker: "B"),
            TranscriptSegment(id: 2, start: 4, end: 5, text: "tre", speaker: "A"),
        ], language: "it", modelName: "m", durationSeconds: 20)
        let anna = UUID()
        let bruno = UUID()
        let flag = UUID()
        let manifest = ParolaDocument.Manifest(
            originalAudioName: "a.wav", modelName: "m", language: "it",
            segmentNotes: ["1": "nota", "2": "altra"], favoriteSegments: [0, 1], durationSeconds: 20,
            speakerAssignments: ["A": anna, "B": bruno], takeMarkers: [2.5], flags: [EntryFlag(id: flag, time: 4.5)], fullTranscriptionWords: 3
        )
        let plan = try Self.plan([1.5..<3.5])

        let result = TranscriptTrim.apply(plan, to: transcript)
        let out = TranscriptTrim.manifest(manifest, plan: plan, result: result)

        #expect(out.favoriteSegments == [0])
        #expect(out.segmentNotes == ["2": "altra"])
        #expect(out.speakerAssignments == ["A": anna])
        #expect(out.flags == [EntryFlag(id: flag, time: 2.5)])
        #expect(out.takeMarkers == nil)
        #expect(out.durationSeconds == 18)
        #expect(out.wordCount == 2)
        #expect(out.fullTranscriptionWords == nil, "a line cut through its middle leaves words and sound that no longer match")
    }

    @Test("the notes written about a take move with its time, and one inside a cut goes")
    func takeNotes() throws {
        let transcript = Transcript(segments: [], language: "it", modelName: "m", durationSeconds: 20)
        let kept = [TakeNote(time: 1, text: "prima"), TakeNote(time: 9, text: "dopo")]
        let manifest = ParolaDocument.Manifest(
            originalAudioName: "a.wav", modelName: "m", language: "it",
            takeNotes: [kept[0], TakeNote(time: 5, text: "tagliata"), kept[1]]
        )
        let plan = try Self.plan([4..<7])

        let out = TranscriptTrim.manifest(manifest, plan: plan, result: TranscriptTrim.apply(plan, to: transcript))

        #expect(out.takeNotes == [kept[0], TakeNote(id: kept[1].id, time: 6, text: "dopo")])
    }

    @Test("the stale marks round-trip, and a mark a later release adds reads as none")
    func staleCoding() throws {
        var transcript = Transcript(segments: [], language: "it", modelName: "m")
        transcript.staleAfterTrim = [.summary, .actionItems]
        let encoder = JSONEncoder()
        let decoded = try JSONDecoder().decode(Transcript.self, from: encoder.encode(transcript))
        #expect(decoded.staleAfterTrim == [.summary, .actionItems])

        let json = #"{"segments":[],"language":"it","modelName":"m","staleAfterTrim":["summary","glossary"]}"#
        let lenient = try JSONDecoder().decode(Transcript.self, from: Data(json.utf8))
        #expect(lenient.staleAfterTrim == nil)
        let plain = try JSONEncoder().encode(Transcript(segments: [], language: "it", modelName: "m"))
        #expect(!String(decoding: plain, as: UTF8.self).contains("staleAfterTrim"))
    }
}
