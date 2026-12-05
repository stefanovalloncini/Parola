import Foundation
import Testing
@testable import ParolaCore

@Suite("Word realign")
struct WordRealignTests {
    private static let text = "the quick brown fox"

    private static func segment(_ text: String = text) -> TranscriptSegment {
        let words = text.split(separator: " ").enumerated().map { index, word in
            WordTiming(id: "7-\(index)", word: " " + word, start: Double(index), end: Double(index) + 1, probability: 0.9, speaker: "A")
        }
        return TranscriptSegment(id: 7, start: 0, end: 4, text: text, speaker: "A", words: words)
    }

    private func realign(_ newText: String, from segment: TranscriptSegment = segment()) -> [WordTiming]? {
        WordRealign.realign(words: segment.words, oldText: segment.text, newText: newText, segment: segment)
    }

    @Test("an unchanged text keeps every word's time, probability and measured mark")
    func unchanged() throws {
        let words = try #require(realign(Self.text))
        #expect(words.map(\.word) == ["the", "quick", "brown", "fox"])
        #expect(words.map(\.start) == [0, 1, 2, 3])
        #expect(words.map(\.probability) == [0.9, 0.9, 0.9, 0.9])
        #expect(words.map(\.estimated) == [nil, nil, nil, nil])
    }

    @Test("a changed run shares out the old run's span by length and is marked estimated")
    func changedRun() throws {
        let words = try #require(realign("the slow red fox"))
        #expect(words.map(\.word) == ["the", "slow", "red", "fox"])
        #expect(words[1].start == 1 && words[2].end == 3)
        #expect(abs(words[1].end - (1 + 2 * 4.0 / 7.0)) < 1e-9)
        #expect(words[1].estimated == true && words[2].estimated == true)
        #expect(words[0].estimated == nil && words[3].estimated == nil)
        #expect(words[3].start == 3 && words[3].end == 4)
        #expect(words.map(\.id) == (0..<4).map { "7-\($0)" })
    }

    @Test("an inserted word shares the time of the word after it")
    func insertion() throws {
        let words = try #require(realign("the very quick brown fox"))
        #expect(words.map(\.word) == ["the", "very", "quick", "brown", "fox"])
        #expect(words[1].start == 1 && words[2].end == 2)
        #expect(words[1].estimated == true && words[2].estimated == true)
        #expect(words[0].start == 0 && words[3].start == 2)
    }

    @Test("an insertion at the end shares the time of the word before it")
    func insertionAtEnd() throws {
        let words = try #require(realign("the quick brown fox jumps"))
        #expect(words[3].start == 3 && words[4].end == 4)
        #expect(words[4].estimated == true)
    }

    @Test("a deleted word takes its time with it")
    func deletion() throws {
        let words = try #require(realign("the brown fox"))
        #expect(words.map(\.word) == ["the", "brown", "fox"])
        #expect(words.map(\.start) == [0, 2, 3])
        #expect(words.map(\.estimated) == [nil, nil, nil])
    }

    @Test("words that never matched the old text are spread over the whole segment")
    func mismatchSpreadsSegment() throws {
        var segment = Self.segment()
        segment.text = "a quick brown fox"
        let words = try #require(realign("a slow brown fox", from: segment))
        #expect(words.map(\.word) == ["a", "slow", "brown", "fox"])
        #expect(words.first?.start == 0 && words.last?.end == 4)
        #expect(words.map(\.estimated) == [true, true, true, true])
        #expect(words.map(\.speaker) == ["A", "A", "A", "A"])
        #expect(words.dropLast().map(\.end) == words.dropFirst().map(\.start))
    }

    @Test("an empty new text or a segment without words gives no words")
    func emptyText() {
        #expect(realign("   ") == nil)
        var bare = Self.segment()
        bare.words = nil
        #expect(realign("the fox", from: bare) == nil)
    }

    @Test("a word saved without the estimated mark loads as measured and the mark round-trips")
    func codable() throws {
        let old = Data(#"{"id":"0-0","word":"hi","start":0,"end":1,"probability":1}"#.utf8)
        let measured = try JSONDecoder().decode(WordTiming.self, from: old)
        #expect(measured.estimated == nil)
        let encodedMeasured = String(decoding: try JSONEncoder().encode(measured), as: UTF8.self)
        #expect(!encodedMeasured.contains("estimated"))

        var estimated = measured
        estimated.estimated = true
        let back = try JSONDecoder().decode(WordTiming.self, from: try JSONEncoder().encode(estimated))
        #expect(back == estimated)
    }

    @Test("replacing a match keeps the other words' timings")
    func replaceKeepsWords() throws {
        let transcript = Transcript(segments: [Self.segment()], language: "en", modelName: "tiny")
        let match = transcript.findMatches("quick")[0]
        let replaced = transcript.applying(replacement: "slow", to: match)
        let words = try #require(replaced.segments[0].words)
        #expect(words.map(\.word) == ["the", "slow", "brown", "fox"])
        #expect(words.map(\.start) == [0, 1, 2, 3])
        #expect(words[1].estimated == true)

        let all = transcript.replacingAll("brown", with: "red")
        #expect(all.segments[0].words?.map(\.start) == [0, 1, 2, 3])
    }
}
