import Testing
@testable import ParolaCore

@Suite("Apple Speech word timings")
struct SpeechRunWordsTests {
    @Test("each timed run becomes one trimmed word with its time and confidence")
    func timedRuns() {
        let words = SpeechRunWords.words(from: [
            SpeechRun(text: "Stefano", start: 0.42, end: 0.72, confidence: 0.97),
            SpeechRun(text: " Valloncini", start: 0.72, end: 1.32, confidence: 0.98),
            SpeechRun(text: " Pixin,", start: 3.12, end: 4.08, confidence: 0.72),
        ], segmentID: 3)
        #expect(words.map(\.id) == ["3-0", "3-1", "3-2"])
        #expect(words.map(\.word) == ["Stefano", "Valloncini", "Pixin,"])
        #expect(words.map(\.start) == [0.42, 0.72, 3.12])
        #expect(words.map(\.end) == [0.72, 1.32, 4.08])
        #expect(words.map(\.probability) == [0.97, 0.98, 0.72])
    }

    @Test("a run without a time joins the word before it, or the word after when it comes first")
    func untimedRuns() {
        let words = SpeechRunWords.words(from: [
            SpeechRun(text: "«", start: nil, end: nil, confidence: nil),
            SpeechRun(text: "Ciao", start: 1.0, end: 1.4, confidence: 0.9),
            SpeechRun(text: "»", start: nil, end: nil, confidence: nil),
            SpeechRun(text: " ", start: nil, end: nil, confidence: nil),
        ], segmentID: 0)
        #expect(words.map(\.word) == ["«Ciao»"])
        #expect(words.first?.start == 1.0)
        #expect(words.first?.end == 1.4)
        #expect(words.first?.probability == 0.9)
    }

    @Test("runs written without spaces each stay a word")
    func unspacedRuns() {
        let words = SpeechRunWords.words(from: [
            SpeechRun(text: "今日", start: 0.0, end: 0.4, confidence: 0.9),
            SpeechRun(text: "は", start: 0.4, end: 0.5, confidence: 0.8),
        ], segmentID: 1)
        #expect(words.map(\.word) == ["今日", "は"])
    }

    @Test("a run with no confidence counts as certain, and untimed runs alone give no words")
    func edges() {
        let sure = SpeechRunWords.words(from: [SpeechRun(text: "ok", start: 0, end: 0.2, confidence: nil)], segmentID: 0)
        #expect(sure.first?.probability == 1)
        #expect(SpeechRunWords.words(from: [SpeechRun(text: ".", start: nil, end: nil, confidence: nil)], segmentID: 0).isEmpty)
    }

    @Test("an untimed run that is a word of its own keeps its space when it joins a neighbour")
    func untimedWord() {
        let after = SpeechRunWords.words(from: [
            SpeechRun(text: " Ciao", start: 1.0, end: 1.4, confidence: 0.9),
            SpeechRun(text: " mondo", start: nil, end: nil, confidence: nil),
        ], segmentID: 0)
        #expect(after.map(\.word) == ["Ciao mondo"])
        #expect(after.first?.start == 1.0)
        #expect(after.first?.end == 1.4)

        let before = SpeechRunWords.words(from: [
            SpeechRun(text: "Ciao", start: nil, end: nil, confidence: nil),
            SpeechRun(text: " mondo", start: 1.0, end: 1.4, confidence: 0.9),
        ], segmentID: 0)
        #expect(before.map(\.word) == ["Ciao mondo"])
    }
}
