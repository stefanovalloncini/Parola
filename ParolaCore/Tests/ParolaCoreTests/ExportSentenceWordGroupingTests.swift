import Foundation
import Testing
@testable import ParolaCore

@Suite("Export grouping by sentence and by word")
struct ExportSentenceWordGroupingTests {

    private func sample() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(
                    id: 0, start: 0, end: 4, text: "Hello there. How are you?", speaker: "Ada",
                    words: [
                        WordTiming(id: "0-0", word: "Hello", start: 0, end: 0.5, probability: 1),
                        WordTiming(id: "0-1", word: "there.", start: 0.5, end: 1, probability: 1),
                        WordTiming(id: "0-2", word: "How", start: 1.5, end: 2, probability: 1),
                        WordTiming(id: "0-3", word: "are", start: 2, end: 2.5, probability: 1),
                        WordTiming(id: "0-4", word: "you?", start: 2.5, end: 4, probability: 1),
                    ]
                ),
                TranscriptSegment(id: 1, start: 4, end: 6, text: "Fine and", speaker: "Ada"),
                TranscriptSegment(id: 2, start: 6, end: 8, text: "you? OK.", speaker: "Ada"),
                TranscriptSegment(id: 3, start: 8, end: 9, text: "Great", speaker: "Grace"),
            ],
            language: "en",
            modelName: "openai_whisper-tiny",
            translation: TranscriptTranslation(
                targetLanguage: "it",
                segments: [0: "Ciao. Come stai?", 1: "Bene e", 2: "tu? Va bene.", 3: "Ottimo"],
                createdAt: Date(timeIntervalSince1970: 0),
                provider: "test"
            )
        )
    }

    private func prepared(_ grouping: ExportGrouping, content: ExportContent = .original) -> Transcript {
        var spec = ExportSpec.standard(for: .json)
        spec.options.grouping = grouping
        spec.options.content = content
        return spec.prepared(sample())
    }

    @Test("sentences end at their punctuation, run across segments, and stop where the speaker changes")
    func sentences() {
        let out = prepared(.sentences)

        #expect(out.segments.map(\.text) == ["Hello there.", "How are you?", "Fine and you?", "OK.", "Great"])
        #expect(out.segments.map(\.start) == [0, 1.5, 4, 7.25, 8])
        #expect(out.segments.map(\.end) == [1, 4, 7, 8, 9])
        #expect(out.segments.map(\.speaker) == ["Ada", "Ada", "Ada", "Ada", "Grace"])
        #expect(out.segments.map(\.id) == [0, 1, 2, 3, 4])
        #expect(out.segments[1].words?.map(\.word) == ["How", "are", "you?"])
        #expect(out.segments[2].words == nil)
    }

    @Test("words come one per segment, timed by their own timings or by their share of the segment")
    func words() {
        let out = prepared(.words)

        #expect(out.segments.map(\.text) == ["Hello", "there.", "How", "are", "you?", "Fine", "and", "you?", "OK.", "Great"])
        #expect(out.segments.prefix(7).map(\.start) == [0, 0.5, 1.5, 2, 2.5, 4, 5.25])
        #expect(out.segments.prefix(7).map(\.end) == [0.5, 1, 2, 2.5, 4, 5, 6])
        #expect(out.segments[0].words?.map(\.word) == ["Hello"])
        #expect(out.segments[5].words == nil)
        #expect(out.segments.last?.speaker == "Grace")
    }

    @Test("beside the original, a segment's translation goes with the piece its last word falls in")
    func translationBeside() {
        let out = prepared(.sentences, content: .both)

        #expect(out.translation?.segments == [1: "Ciao. Come stai?", 2: "Bene e", 3: "tu? Va bene.", 4: "Ottimo"])
    }

    @Test("a translation alone is cut into its own sentences")
    func translationAlone() {
        let out = prepared(.sentences, content: .translation)

        #expect(out.segments.map(\.text) == ["Ciao.", "Come stai?", "Bene e tu?", "Va bene.", "Ottimo"])
        #expect(out.segments.compactMap(\.words).isEmpty)
        #expect(out.translation == nil)
    }

    @Test("subtitles get one cue per sentence")
    func subtitleCuePerSentence() throws {
        var spec = ExportSpec.standard(for: .srt)
        spec.options.grouping = .sentences
        let srt = try Exporters.exporter(for: spec).renderText(sample())

        #expect(srt.contains("00:00:00,000 --> 00:00:01,000\nHello there.\n"))
        #expect(srt.contains("How are you?\n"))
        #expect(srt.contains("Fine and you?\n"))
    }

    @Test("the two new groupings keep their names in a saved preset")
    func groupingsRoundTrip() throws {
        for grouping in [ExportGrouping.sentences, .words] {
            let options = ExportOptions(grouping: grouping)
            #expect(try JSONDecoder().decode(ExportOptions.self, from: JSONEncoder().encode(options)).grouping == grouping)
        }
        #expect(ExportGrouping.allCases == [.none, .speakerParagraphs, .sentences, .words])
    }

    @Test("a stored break ends the sentence, except in captions")
    func storedParagraphBreak() {
        var transcript = sample()
        transcript.segments[2].paragraphBreak = true
        transcript.segments[1].paragraphBreak = false
        var spec = ExportSpec.standard(for: .json)
        spec.options.grouping = .sentences
        #expect(spec.prepared(transcript).segments.map(\.text) == ["Hello there.", "How are you?", "Fine and", "you?", "OK.", "Great"])
        var captions = ExportSpec.standard(for: .srt)
        captions.options.grouping = .sentences
        #expect(captions.prepared(transcript).segments.map(\.text) == ["Hello there.", "How are you?", "Fine and you?", "OK.", "Great"])
    }
}
