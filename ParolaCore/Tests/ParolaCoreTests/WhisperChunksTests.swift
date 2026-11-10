import Foundation
import Testing
import os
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

    /// EN cafe's shape: voice that never drops under EnergyVAD's 0.02, and sentence gaps left to the noise.
    private static func loud(_ seconds: Double) -> [Float] { voice(seconds).map { $0 * 4 } }

    private static func cafe(noise: Float) -> [Float] {
        loud(8) + pause(2.5, level: noise) + loud(9.5) + pause(2.5, level: noise) + loud(17.5)
    }

    @Test("a cut WhisperKit puts inside speech under noise moves to the sentence gap and is heard past")
    func cutInNoiseMovesToTheGap() async throws {
        let recording = Self.cafe(noise: 0.04)
        let window = 30 * Self.rate
        let whisperKit = try await VADAudioChunker(vad: EnergyVAD())
            .chunkAll(audioArray: recording, maxChunkLength: window, decodeOptions: nil)
        #expect(whisperKit.first?.audioSamples.count == window)

        let cut = WhisperChunks.chunks(recording, window: window, vad: EnergyVAD())
        #expect(cut.chunks.count == 2)
        #expect((Self.at(18)...Self.at(20.5)).contains(cut.chunks[0].upperBound))
        #expect(cut.chunks.last?.upperBound == recording.count)
        #expect(cut.moved == [cut.chunks[0].upperBound])
        let pieces = WhisperChunks.pieces(cut.chunks, in: recording, moved: cut.moved)
        #expect(pieces[0].heardTo == cut.chunks[0].upperBound + Self.at(4))

        let babble = WhisperChunks.chunks(Self.cafe(noise: 0.1), window: window, vad: EnergyVAD())
        #expect(babble.chunks.first?.upperBound == window)
        #expect(babble.moved.isEmpty)
    }

    @Test("cuts already in the quietest pause stay where WhisperKit puts them")
    func quietCutsStay() async throws {
        let recording = Self.recording + Self.pause(1, level: 0) + Self.voice(25)
        let window = 30 * Self.rate
        let whisperKit = try await VADAudioChunker(vad: EnergyVAD())
            .chunkAll(audioArray: recording, maxChunkLength: window, decodeOptions: nil)
            .map { $0.seekOffsetIndex..<($0.seekOffsetIndex + $0.audioSamples.count) }
        let cut = WhisperChunks.chunks(recording, window: window, vad: EnergyVAD())
        #expect(whisperKit.count == 3)
        #expect(cut.chunks == whisperKit)
        #expect(cut.moved.isEmpty)
    }

    /// AMI ES2004d's shape: a meeting recorded so quietly that none of it reaches EnergyVAD's 0.02.
    @Test("a recording under EnergyVAD's level is cut in its pause, not where WhisperKit cuts inside the speech")
    func quietRecordingIsCutInItsPause() async throws {
        let quiet = { (seconds: Double) in Self.voice(seconds).map { $0 / 4 } }
        let recording = quiet(19) + Self.pause(1, level: 0.0005) + quiet(19)
        let window = 30 * Self.rate
        let whisperKit = try await VADAudioChunker(vad: EnergyVAD())
            .chunkAll(audioArray: recording, maxChunkLength: window, decodeOptions: nil)
        #expect(whisperKit.first?.audioSamples.count == Self.at(22.5))

        let cut = WhisperChunks.chunks(recording, window: window, vad: EnergyVAD())
        #expect(cut.chunks.count == 2)
        #expect((Self.at(19)...Self.at(20)).contains(cut.chunks[0].upperBound))
        #expect(cut.chunks.last?.upperBound == recording.count)
        #expect(cut.moved.isEmpty)
    }

    /// Decodes nothing; notes the options each piece's audio, told apart by its length, was handed.
    private final class OptionsTakingKit: WhisperKit {
        let taken = OSAllocatedUnfairLock<[Int: DecodingOptions]>(initialState: [:])

        override func transcribe(
            audioArray: [Float],
            decodeOptions: DecodingOptions? = nil,
            callback: TranscriptionCallback? = nil,
            segmentCallback: SegmentDiscoveryCallback? = nil
        ) async throws -> [TranscriptionResult] {
            taken.withLock { $0[audioArray.count] = decodeOptions }
            return []
        }
    }

    @Test("a piece after WhisperKit's first batch of 16 is decoded with its own options, not its batch slot's")
    func laterBatchesKeepTheirOptions() async throws {
        let kit = try await OptionsTakingKit(WhisperKitConfig(
            model: "tiny", verbose: false, logLevel: .none, prewarm: false, load: false, download: false
        ))
        var pieces: [WhisperChunks.Piece] = []
        var start = 0
        for index in 0..<20 {
            let end = start + (index + 1) * 100
            pieces.append(WhisperChunks.Piece(start: start, end: end, heardTo: index == 17 ? end + 50 : end))
            start = end
        }
        let options = DecodingOptions(concurrentWorkerCount: 16, chunkingStrategy: .vad)
        let results = await WhisperChunks.decode(pieces, of: [Float](repeating: 0, count: start), options: options, kit: kit)

        #expect(results.count == pieces.count)
        let taken = kit.taken.withLock { $0 }
        for piece in pieces {
            let wanted = WhisperChunks.options(options, for: piece)
            #expect(taken[piece.heardTo - piece.start]?.windowClipTime == wanted.windowClipTime)
            #expect(taken[piece.heardTo - piece.start]?.wordTimestamps == wanted.wordTimestamps)
        }
    }

    @Test("a decode heard past its cut that opens 8 s in or later is one to decode again")
    func lateOpenings() {
        #expect(WhisperChunks.opensLate([TranscriptionSegment(start: 22.2, end: 24.9, text: " fair till he went away.")]))
        #expect(!WhisperChunks.opensLate([TranscriptionSegment(start: 1.2, end: 10.6, text: " Then he kissed")]))
        #expect(!WhisperChunks.opensLate([]))
    }
}
