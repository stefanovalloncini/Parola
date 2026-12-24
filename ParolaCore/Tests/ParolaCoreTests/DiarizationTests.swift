import Foundation
import Testing
@preconcurrency import SpeakerKit
@testable import ParolaCore

@Suite("Diarization merge")
struct DiarizationTests {
    private func speakerSegment(_ id: Int, _ start: Float, _ end: Float) -> SpeakerSegment {
        SpeakerSegment(
            speaker: .speakerId(id),
            startTime: start,
            endTime: end,
            frameRate: 100
        )
    }

    private func diarization(_ segments: [SpeakerSegment]) -> DiarizationResult {
        DiarizationResult(
            speakerCount: 2,
            totalFrames: 10_000,
            frameRate: 100,
            segments: segments
        )
    }

    private func word(_ idx: Int, _ start: Double, _ end: Double, _ text: String) -> WordTiming {
        WordTiming(
            id: "0-\(idx)",
            word: text,
            start: start,
            end: end,
            probability: 1.0
        )
    }

    @Test("a segment with no words gets the dominant speaker by overlap")
    func segmentWithoutWordsGetsDominantSpeaker() {
        let seg = TranscriptSegment(id: 0, start: 0, end: 5, text: "hi there")
        let transcript = Transcript(segments: [seg], language: "en", modelName: "tiny")
        let result = diarization([
            speakerSegment(0, 0, 4),
            speakerSegment(1, 4, 5)
        ])
        let merged = DiarizationService.merge(transcript: transcript, diarization: result)
        #expect(merged.segments.count == 1)
        #expect(merged.segments[0].speaker == "Speaker 1")
    }

    @Test("words inside a single speaker run stay in one segment")
    func singleSpeakerKeepsOneSegment() {
        let words = [
            word(0, 0, 1, "hello"),
            word(1, 1, 2, "world")
        ]
        let seg = TranscriptSegment(id: 0, start: 0, end: 2, text: "hello world", words: words)
        let transcript = Transcript(segments: [seg], language: "en", modelName: "tiny")
        let result = diarization([
            speakerSegment(0, 0, 2)
        ])
        let merged = DiarizationService.merge(transcript: transcript, diarization: result)
        #expect(merged.segments.count == 1)
        #expect(merged.segments[0].speaker == "Speaker 1")
        #expect(merged.segments[0].words?.allSatisfy { $0.speaker == "Speaker 1" } == true)
    }

    @Test("speaker change inside a segment splits it on the boundary")
    func speakerChangeSplitsSegment() {
        let words = [
            word(0, 0, 1, "hi"),
            word(1, 1, 2, "there"),
            word(2, 2, 3, "ok"),
            word(3, 3, 4, "sure")
        ]
        let seg = TranscriptSegment(id: 10, start: 0, end: 4, text: "hi there ok sure", words: words)
        let transcript = Transcript(segments: [seg], language: "en", modelName: "tiny")
        let result = diarization([
            speakerSegment(0, 0, 2),
            speakerSegment(1, 2, 4)
        ])
        let merged = DiarizationService.merge(transcript: transcript, diarization: result)
        #expect(merged.segments.count == 2)
        #expect(merged.segments[0].speaker == "Speaker 1")
        #expect(merged.segments[1].speaker == "Speaker 2")
        #expect(merged.segments[0].id == 10)
        #expect(merged.segments[1].id != 10)
        #expect(merged.segments[0].words?.count == 2)
        #expect(merged.segments[1].words?.count == 2)
    }

    @Test("a speaker-split run keeps elisions whole when rebuilding text")
    func splitRunKeepsElisionsWhole() {
        let words = [
            word(0, 0, 1, "l"),
            word(1, 1, 2, "'altro"),
            word(2, 2, 3, "che"),
            word(3, 3, 4, "un"),
            word(4, 4, 5, "po'"),
            word(5, 5, 6, "qua")
        ]
        let seg = TranscriptSegment(id: 0, start: 0, end: 6, text: "l'altro che un po' qua", words: words)
        let transcript = Transcript(segments: [seg], language: "it", modelName: "tiny")
        let result = diarization([
            speakerSegment(0, 0, 3),
            speakerSegment(1, 3, 6)
        ])
        let merged = DiarizationService.merge(transcript: transcript, diarization: result)
        #expect(merged.segments.count == 2)
        #expect(merged.segments[0].text == "l'altro che")
        #expect(merged.segments[1].text == "un po' qua")
    }

    @Test("a Japanese line split between speakers keeps its text without spaces")
    func splitRunKeepsJapaneseWhole() {
        let words = [
            word(0, 0, 1, "今日"),
            word(1, 1, 2, "は、"),
            word(2, 2, 3, "いい"),
            word(3, 3, 4, "天気です。")
        ]
        let seg = TranscriptSegment(id: 0, start: 0, end: 4, text: "今日は、いい天気です。", words: words)
        let transcript = Transcript(segments: [seg], language: "ja", modelName: "tiny")
        let result = diarization([
            speakerSegment(0, 0, 2),
            speakerSegment(1, 2, 4)
        ])
        let merged = DiarizationService.merge(transcript: transcript, diarization: result)
        #expect(merged.segments.map(\.text) == ["今日は、", "いい天気です。"])
    }

    @Test("punctuation standing alone stays with the word before it, whether nobody or the next speaker holds its moment", arguments: [10.9, 10.45] as [Float])
    func loneMarkGoesWithTheWordBefore(nextTurn: Float) {
        let words = [
            word(0, 10, 10.2, "ça"),
            word(1, 10.2, 10.5, "va"),
            word(2, 10.5, 10.5, "?"),
            word(3, 11, 11.4, "Oui.")
        ]
        let seg = TranscriptSegment(id: 0, start: 10, end: 11.4, text: "ça va ? Oui.", words: words)
        let transcript = Transcript(segments: [seg], language: "fr", modelName: "tiny")
        let result = diarization([
            speakerSegment(0, 9, 10.42),
            speakerSegment(1, nextTurn, 12)
        ])
        let merged = DiarizationService.merge(transcript: transcript, diarization: result)
        #expect(merged.segments.map(\.text) == ["ça va ?", "Oui."])
        #expect(merged.segments.map(\.speaker) == ["Speaker 1", "Speaker 2"])
    }

    @Test("words inherit their per-word speaker when present")
    func wordsCarrySpeakerLabel() {
        let words = [
            word(0, 0, 1, "ciao"),
            word(1, 1, 2, "tutti")
        ]
        let seg = TranscriptSegment(id: 0, start: 0, end: 2, text: "ciao tutti", words: words)
        let transcript = Transcript(segments: [seg], language: "it", modelName: "tiny")
        let result = diarization([speakerSegment(2, 0, 2)])
        let merged = DiarizationService.merge(transcript: transcript, diarization: result)
        let firstWord = try? #require(merged.segments.first?.words?.first)
        #expect(firstWord?.speaker == "Speaker 1")
    }

    @Test("speakers are numbered as they first speak, whatever number the diarizer gave them")
    func numbersFollowTheTranscript() {
        let lines = [(0.0, "Ciao Anna"), (5, "Ciao"), (10, "Come va?")].enumerated().map { index, line in
            TranscriptSegment(id: index, start: line.0, end: line.0 + 4, text: line.1)
        }
        let result = diarization([speakerSegment(0, 4.2, 4.6), speakerSegment(2, 0, 4), speakerSegment(1, 5, 9), speakerSegment(2, 10, 14)])
        let merged = DiarizationService.merge(transcript: Transcript(segments: lines, language: "it", modelName: "tiny"), diarization: result)
        #expect(merged.segments.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 1"])
    }

    @Test("a speaker split renumbers each part's words to its own segment id")
    func splitRenumbersWordIDs() throws {
        let words = [
            word(0, 0, 1, "hi"),
            word(1, 1, 2, "there"),
            word(2, 2, 3, "ok"),
            word(3, 3, 4, "sure")
        ]
        let seg = TranscriptSegment(id: 10, start: 0, end: 4, text: "hi there ok sure", words: words)
        let transcript = Transcript(segments: [seg], language: "en", modelName: "tiny")
        let result = diarization([
            speakerSegment(0, 0, 2),
            speakerSegment(1, 2, 4)
        ])
        let merged = DiarizationService.merge(transcript: transcript, diarization: result)
        #expect(merged.segments.count == 2)
        for segment in merged.segments {
            let segWords = try #require(segment.words)
            let expected = segWords.indices.map { "\(segment.id)-\($0)" }
            #expect(segWords.map(\.id) == expected)
        }
    }

    private func line(_ texts: [(String, Double, Double)], id: Int = 0) -> TranscriptSegment {
        let words = texts.enumerated().map { word($0, $1.1, $1.2, $1.0) }
        return TranscriptSegment(
            id: id, start: words[0].start, end: words[words.count - 1].end, text: texts.map(\.0).joined(separator: " "), words: words
        )
    }

    private func merged(_ lines: [TranscriptSegment], _ voices: [SpeakerSegment], isCountGiven: Bool = false) -> [TranscriptSegment] {
        DiarizationService.merge(
            transcript: Transcript(segments: lines, language: "en", modelName: "tiny"), diarization: diarization(voices),
            isCountGiven: isCountGiven
        ).segments
    }

    @Test("a word nobody was heard under stays in its line, under its neighbors' name")
    func gapInTheVoicesDoesNotCutALine() {
        let lines = merged(
            [line([("we", 0, 0.3), ("ship", 0.3, 0.7), ("on", 0.7, 0.9), ("Monday.", 0.9, 1.5)])],
            [speakerSegment(0, 0, 0.65), speakerSegment(0, 0.95, 1.5), speakerSegment(1, 3, 9)]
        )
        #expect(lines.map(\.text) == ["we ship on Monday."])
        #expect(lines.first?.words?.allSatisfy { $0.speaker == "Speaker 1" } == true)
    }

    @Test("a voice behind a sentence doesn't cut it, and a short answer after one is its speaker's")
    func shortAnswersAreKept() {
        let lines = merged(
            [line([
                ("we", 0, 0.3), ("could", 0.3, 0.7), ("ship", 0.7, 1.1), ("on", 1.1, 1.3), ("Monday?", 1.3, 1.9),
                ("Yes.", 2.2, 2.6), ("Good.", 3, 3.4)
            ])],
            [speakerSegment(0, 0, 0.7), speakerSegment(1, 0.7, 1.1), speakerSegment(0, 1.1, 1.9), speakerSegment(1, 2.1, 2.7),
             speakerSegment(0, 2.9, 3.5), speakerSegment(1, 20, 30)]
        )
        #expect(lines.map(\.text) == ["we could ship on Monday?", "Yes.", "Good."])
        #expect(lines.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 1"])
    }

    @Test("a line without word times is cut where the voice changes")
    func lineWithoutWordsIsCut() {
        let shared = TranscriptSegment(id: 4, start: 10, end: 20, text: "Ci vediamo lunedì mattina? Sì, alle nove va bene.")
        let lines = merged([shared], [speakerSegment(0, 10, 15.4), speakerSegment(1, 15.6, 20)])
        #expect(lines.map(\.text) == ["Ci vediamo lunedì mattina?", "Sì, alle nove va bene."])
        #expect(lines.map(\.speaker) == ["Speaker 1", "Speaker 2"])
        #expect(lines.map(\.id) == [4, 5])
        #expect(lines.first?.start == 10 && lines.last?.end == 20 && lines.first?.end == lines.last?.start)
    }

    @Test("somebody heard for a moment is a speaker only when the number of people was given")
    func momentaryVoices() {
        let lines = [line([("So", 0, 1), ("that", 1, 2), ("is", 2, 3), ("settled.", 3, 4)]), line([("Right.", 60, 62)], id: 1)]
        let voices = [speakerSegment(0, 0, 60), speakerSegment(1, 60, 61.1)]
        #expect(Set(merged(lines, voices).map(\.speaker)) == ["Speaker 1"])
        #expect(merged(lines, voices, isCountGiven: true).map(\.speaker) == ["Speaker 1", "Speaker 2"])
    }

    @Test("a labelled transcript names the speaker model, and a relabel carries the name over")
    func labellingRecordsTheSpeakerModel() throws {
        let seg = TranscriptSegment(id: 0, start: 0, end: 5, text: "hi there")
        let transcript = Transcript(segments: [seg], language: "en", modelName: "tiny")
        #expect(transcript.speakerModelName == nil)

        let merged = DiarizationService.merge(transcript: transcript, diarization: diarization([speakerSegment(0, 0, 5)]))
        #expect(merged.speakerModelName == ModelStore.speakerKitModelName)
        #expect(transcript.takingSpeakers(from: merged).speakerModelName == ModelStore.speakerKitModelName)

        let decoded = try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(merged))
        #expect(decoded.speakerModelName == ModelStore.speakerKitModelName)
        let older = try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(transcript))
        #expect(older.speakerModelName == nil)
    }
}
