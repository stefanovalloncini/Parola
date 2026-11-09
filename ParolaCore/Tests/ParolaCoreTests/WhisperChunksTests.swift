import Foundation
import Testing
@preconcurrency import WhisperKit
@testable import ParolaCore

/// IT babble10's shape: sentences with pauses, one cut in a silent pause and one in babble 14 dB under the voice.
@Suite("Whisper chunks")
struct WhisperChunksTests {
    private static let rate = WhisperKit.sampleRate

    /// `seconds` of voice at 0.05 RMS, a third of each 100 ms quieter, so it reads as speech and not a tone.
    private static func voice(_ seconds: Double) -> [Float] {
        (0..<Int(seconds * 10)).flatMap { [Float](repeating: $0.isMultiple(of: 3) ? 0.02 : 0.05, count: rate / 10) }
    }

    private static func pause(_ seconds: Double, level: Float) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { $0.isMultiple(of: 2) ? level : -level }
    }

    private static func at(_ seconds: Double) -> Int { Int(seconds * Double(rate)) }

    private static let recording = voice(9.5) + pause(1, level: 0) + voice(9) + pause(1, level: 0.01) + voice(9.5)
    private static let chunks = [0..<at(10), at(10)..<at(20), at(20)..<recording.count]

    @Test("only a chunk cut in a noisy pause is heard past its cut, and never past the recording")
    func noisyCutsAreHeardPast() {
        let pieces = WhisperChunks.pieces(Self.chunks, in: Self.recording)
        #expect(pieces.map(\.start) == Self.chunks.map(\.lowerBound))
        #expect(pieces.map(\.end) == Self.chunks.map(\.upperBound))
        #expect(pieces.map(\.heardTo) == [Self.at(10), Self.at(24), Self.recording.count])

        let long = WhisperChunks.pieces(Self.chunks, in: Self.recording, lookahead: 20)
        #expect(long[1].heardTo == Self.recording.count)
    }

    @Test("a piece heard past its cut keeps what was said before it, word by word, and stops seeking there")
    func linesPastTheCutGo() {
        let piece = WhisperChunks.Piece(start: Self.at(10), end: Self.at(20), heardTo: Self.at(24))
        let words = [
            WordTiming(word: " sono", tokens: [1], start: 4, end: 4.5, probability: 1),
            WordTiming(word: " costituite", tokens: [2], start: 4.5, end: 5.5, probability: 1),
            WordTiming(word: " dal", tokens: [3], start: 5.5, end: 6, probability: 1),
            WordTiming(word: " flusso.", tokens: [4], start: 6, end: 9.5, probability: 1),
            WordTiming(word: " Del", tokens: [5], start: 10, end: 10.4, probability: 1),
            WordTiming(word: " Potro", tokens: [6], start: 10.4, end: 11.5, probability: 1),
        ]
        let segments = [
            TranscriptionSegment(seek: 0, start: 0, end: 4, text: " Le correnti di risacca"),
            TranscriptionSegment(seek: 0, start: 4, end: 11.5, text: " sono costituite dal flusso. Del Potro", words: words),
            TranscriptionSegment(seek: 0, start: 9.8, end: 12, text: " ha avuto"),
            TranscriptionSegment(seek: 0, start: 12, end: 14, text: " un vantaggio.", words: [
                WordTiming(word: " un vantaggio.", tokens: [7], start: 12, end: 14, probability: 1),
            ]),
        ]
        let kept = WhisperChunks.kept(segments, of: piece, keepsWords: false)
        #expect(kept.map(\.text) == [" Le correnti di risacca", " sono costituite dal flusso."])
        #expect(kept.map(\.start) == [10, 14])
        #expect(kept.map(\.end) == [14, 19.5])
        #expect(kept.map(\.seek) == [Self.at(10), Self.at(10)])
        #expect(kept.allSatisfy { $0.words == nil })
        #expect(WhisperChunks.kept(segments, of: piece, keepsWords: true)[1].words?.map(\.end) == [14.5, 15.5, 16, 19.5])

        var plain = piece
        plain.heardTo = plain.end
        #expect(WhisperChunks.kept(segments, of: plain, keepsWords: false).map(\.start) == [10, 14, 19.8, 22])

        let options = WhisperChunks.options(DecodingOptions(chunkingStrategy: .vad), for: piece)
        #expect(options.chunkingStrategy == ChunkingStrategy.none)
        #expect(options.windowClipTime == 5)
        #expect(options.wordTimestamps)
        #expect(!WhisperChunks.options(DecodingOptions(chunkingStrategy: .vad), for: plain).wordTimestamps)
    }

    @Test("a decode heard past its cut that opens 8 s in or later is one to decode again")
    func lateOpenings() {
        #expect(WhisperChunks.opensLate([TranscriptionSegment(start: 22.2, end: 24.9, text: " fair till he went away.")]))
        #expect(!WhisperChunks.opensLate([TranscriptionSegment(start: 1.2, end: 10.6, text: " Then he kissed")]))
        #expect(!WhisperChunks.opensLate([]))
    }
}
