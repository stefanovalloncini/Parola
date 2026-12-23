import FluidAudio
import Foundation
import Testing
@testable import ParolaCore

@Suite("Cohere windows and words")
struct CohereWindowsTests {
    private typealias Word = CohereWindows.Word

    private func word(_ text: String, _ start: Double, _ end: Double) -> Word {
        Word(text: text, start: start, end: end, confidence: 0.9)
    }

    private func timing(_ text: String, _ start: Double, _ end: Double) -> TokenTiming {
        TokenTiming(token: "\u{2581}" + text, tokenId: -1, startTime: start, endTime: end, confidence: 0.9)
    }

    @Test("a word that steps back at a window seam comes after the one before it, and nothing leaves the file")
    func seamStepIsMadeMonotonic() {
        let words = [
            word("the", 28.40, 28.60), word("budget", 28.62, 29.10),
            word("for", 24.50, 24.70), word("next", 29.20, 29.50), word("year", 30.90, 31.40),
        ]

        let fixed = CohereWindows.inOrder(words, duration: 31.0)

        let times = fixed.map { [$0.start, $0.end] }
        #expect(times == [[28.40, 28.60], [28.62, 29.10], [29.10, 29.10], [29.20, 29.50], [30.90, 31.0]])
        #expect(fixed.map(\.text) == words.map(\.text))
        for (previous, next) in zip(fixed, fixed.dropFirst()) {
            #expect(next.start >= previous.end)
        }
        #expect(fixed.allSatisfy { $0.start >= 0 && $0.end <= 31.0 && $0.end >= $0.start })
    }

    @Test("a window that filled the decoder lost what follows its last word; one with no times lost all of it")
    func filledWindowsLoseTheirEnd() {
        let filled = CohereWindows.Decoded(range: 320_000..<640_000, text: "Hello there", timings: [timing("Hello", 0.10, 0.42), timing("there", 0.50, 12.5)])
        let untimed = CohereWindows.Decoded(range: 320_000..<640_000, text: "Hello there", timings: [])
        #expect(CohereWindows.lostEnd(of: filled) == 7.5)
        #expect(CohereWindows.lostEnd(of: untimed) == 20)
    }

    @Test("a file that reads as ended before its end is counted as lost; one within a second of its length isn't")
    func shortReadsAreCounted() {
        let short = LostAudio(), whole = LostAudio()
        short.noteShortRead(100, of: 130)
        whole.noteShortRead(119.5, of: 120)
        whole.noteShortRead(100, of: nil)
        #expect(short.skipped == SkippedAudio(seconds: 30, places: 1))
        #expect(whole.skipped == nil)
        #expect(SkippedAudio.joined(short.skipped, SkippedAudio(seconds: 2, places: 3)) == SkippedAudio(seconds: 32, places: 4))
    }

    @Test("a chunk's word times move by its start, rounded to FluidAudio's 10 ms grid")
    func chunkTimesMoveByItsStart() {
        let chunk = CohereWindows.Decoded(
            range: 320_085..<480_000, text: "Hello there.", timings: [timing("Hello", 0.10, 0.42), timing("there.", 0.50, 0.90)]
        )

        let words = CohereWindows.words(in: chunk, spaceless: false)

        #expect(words.map(\.text) == ["Hello", "there."])
        #expect(words.map { ($0.start * 1000).rounded() } == [20_110, 20_510])
        #expect(words.map { ($0.end * 1000).rounded() } == [20_430, 20_910])
        #expect(words.allSatisfy { !$0.estimated })
    }

    @Test("punctuation standing alone keeps its place in the text at the end of the word before it")
    func loosePunctuationIsKept() {
        let chunk = CohereWindows.Decoded(
            range: 0..<160_000, text: "Wait — what?", timings: [timing("Wait", 0.20, 0.50), timing("what?", 1.10, 1.40)]
        )

        let words = CohereWindows.words(in: chunk, spaceless: false)

        #expect(words.map(\.text) == ["Wait", "—", "what?"])
        #expect(words[1].start == 0.50 && words[1].end == 0.50 && words[1].estimated)
        #expect(!words[0].estimated && !words[2].estimated)
    }

    @Test("a chunk the alignment heads could not time shares its span among its words")
    func untimedChunkSharesItsSpan() {
        let chunk = CohereWindows.Decoded(range: 48_000..<96_000, text: "uno due tre", timings: [])

        let words = CohereWindows.words(in: chunk, spaceless: false)

        #expect(words.map(\.text) == ["uno", "due", "tre"])
        #expect(words.map(\.start) == [3, 4, 5])
        #expect(words.map(\.end) == [4, 5, 6])
        #expect(words.allSatisfy { $0.estimated })
    }

    @Test("a file that fits one model window is decoded whole")
    func shortFileIsOneChunk() {
        var reads = 0
        let plan = CohereWindows.plan(sampleCount: 35 * 16_000) { _, count in
            reads += 1
            return [Float](repeating: 0.1, count: count)
        }
        #expect(plan == [0..<560_000])
        #expect(reads == 0)
        let empty = CohereWindows.plan(sampleCount: 0) { _, count in [Float](repeating: 0, count: count) }
        #expect(empty.isEmpty)
    }

    @Test("a long file is cut in chunks of at most 20 s at the quietest 100 ms of each chunk's last 10 s")
    func longFileIsCutAtPauses() {
        let rate = 16_000
        let total = 50 * rate
        let pause = 15 * rate + 3_200
        let audio = (0..<total).map { index -> Float in
            (pause..<(pause + 1_600)).contains(index) ? 0 : 0.2 * Float(sin(Double(index) * 0.05))
        }

        let plan = CohereWindows.plan(sampleCount: total) { start, count in Array(audio[start..<(start + count)]) }

        #expect(plan.first == 0..<pause)
        #expect(plan.last?.upperBound == total)
        #expect(plan.allSatisfy { $0.count <= 20 * rate })
        for (previous, next) in zip(plan, plan.dropFirst()) {
            #expect(previous.upperBound == next.lowerBound)
        }
    }

    @Test("segments break at a pause and after a sentence, and carry words only when asked")
    func segmentsBreakAtPausesAndSentences() {
        let sentence = (0..<20).map { word("w\($0)", Double($0) * 0.3, Double($0) * 0.3 + 0.25) }
        var words = sentence
        words[19].text = "end."
        words.append(word("next", 6.05, 6.3))
        words.append(word("after", 7.5, 7.9))

        let withWords = CohereWindows.segments(from: words, includeWords: true)
        let plain = CohereWindows.segments(from: words, includeWords: false)

        #expect(withWords.map(\.words?.count) == [20, 1, 1])
        #expect(withWords[0].text.hasSuffix("w18 end."))
        #expect(withWords.map(\.start) == [0, 6.05, 7.5])
        #expect(plain.map(\.text) == withWords.map(\.text))
        #expect(plain.allSatisfy { $0.words == nil })
    }

    private func pieces(_ texts: [String]) -> [TokenTiming] {
        texts.enumerated().map { index, text in timing(text, Double(index) * 0.2, Double(index) * 0.2 + 0.15) }
    }

    private func spacelessText(_ text: String, timed: [String], language: CohereAsrConfig.Language?) -> (text: String, words: [String]) {
        let chunk = CohereWindows.Decoded(range: 0..<160_000, text: text, timings: pieces(timed))
        let words = CohereWindows.words(in: chunk, spaceless: CohereWindows.isSpaceless(text, language: language))
        let segments = CohereWindows.segments(from: words, includeWords: false)
        return (segments.map(\.text).joined(), words.map(\.text))
    }

    @Test("Japanese keeps the punctuation the alignment heads leave untimed, named or on Auto")
    func japanesePunctuationIsKept() {
        let timed = ["今日", "は", "いい", "天気", "です"]
        for language in [CohereAsrConfig.Language.japanese, nil] {
            let result = spacelessText("今日は、いい天気です。", timed: timed, language: language)
            #expect(result.text == "今日は、いい天気です。", "\(String(describing: language))")
            #expect(result.words == ["今日", "は、", "いい", "天気", "です。"], "\(String(describing: language))")
        }
    }

    @Test("Chinese keeps both sentence ends, named or on Auto")
    func chineseSentenceEndsAreKept() {
        let timed = ["今", "天", "天", "气", "很", "好", "我", "们", "走", "吧"]
        for language in [CohereAsrConfig.Language.chinese, nil] {
            let result = spacelessText("今天天气很好。我们走吧。", timed: timed, language: language)
            #expect(result.text == "今天天气很好。我们走吧。", "\(String(describing: language))")
        }
    }

    @Test("a character the model spelled in bytes, which the heads cannot time, stays in the text")
    func byteSpelledCharacterIsKept() {
        let result = spacelessText("「我爱鳕鱼。」", timed: ["我", "爱", "鱼"], language: nil)
        #expect(result.text == "「我爱鳕鱼。」")
        #expect(result.words == ["「我", "爱鳕", "鱼。」"])
    }

    @Test("a timed piece the text does not hold falls back to the chunk's text over its span")
    func unmatchedPieceKeepsTheText() {
        let result = spacelessText("今日は", timed: ["明日"], language: .japanese)
        #expect(result.text == "今日は")
    }

    @Test("Japanese and Chinese pieces join with no space")
    func spacelessTextJoinsPieces() {
        #expect(CohereWindows.isSpaceless("今日はいい天気です", language: nil))
        #expect(CohereWindows.isSpaceless("anything", language: .japanese))
        #expect(!CohereWindows.isSpaceless("Buongiorno a tutti", language: nil))
        let segments = CohereWindows.segments(
            from: [("今日", 0, 0.3), ("は", 0.3, 0.4)].map { Word(text: $0, start: $1, end: $2, confidence: 0.9, spaceless: true) },
            includeWords: false
        )
        #expect(segments.map(\.text) == ["今日は"])
    }

    @Test("a Japanese answer in an English recording keeps its punctuation and gains no spaces")
    func japaneseChunkAmongEnglishOnes() {
        let english = CohereWindows.Decoded(
            range: 0..<160_000, text: "How are you?", timings: [timing("How", 9.2, 9.4), timing("are", 9.4, 9.6), timing("you?", 9.6, 9.9)]
        )
        let japanese = CohereWindows.Decoded(range: 160_000..<320_000, text: "元気です、ありがとう。", timings: pieces(["元気", "です", "ありがとう"]))

        let words = [english, japanese].flatMap {
            CohereWindows.words(in: $0, spaceless: CohereWindows.isSpaceless($0.text, language: nil))
        }

        #expect(CohereWindows.segments(from: words, includeWords: false).map(\.text) == ["How are you? 元気です、ありがとう。"])
    }

    @Test("a window that filled the decoder is cut at the quietest point of its middle third, and a sliver isn't cut")
    func filledWindowIsCutAtAPause() {
        let rate = 16_000
        let pause = 14 * rate
        let louderPause = 2 * rate
        let audio = (0..<(30 * rate)).map { index -> Float in
            if (louderPause..<(louderPause + 3_200)).contains(index) { return 0 }
            return (pause..<(pause + 3_200)).contains(index) ? 0.001 : 0.2 * Float(sin(Double(index) * 0.05))
        }

        #expect(CohereWindows.halfway(in: audio) == pause)
        #expect(CohereWindows.halfway(in: Array(audio.prefix(4_000))) == nil)
    }
}
