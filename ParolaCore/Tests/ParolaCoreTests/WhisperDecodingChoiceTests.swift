import Testing
import WhisperKit
@testable import ParolaCore

@Suite("Whisper decoding choices")
struct WhisperDecodingChoiceTests {
    private func decoding(_ choice: WhisperDecoding) -> DecodingOptions {
        WhisperKitTranscriber.decodingOptions(
            for: TranscriptionOptions(whisperDecoding: choice), pin: (language: nil, detectLanguage: true)
        )
    }

    private func live(_ choice: WhisperDecoding) -> DecodingOptions {
        StreamingTranscriptionSession.liveDecodingOptions(for: TranscriptionOptions(whisperDecoding: choice))
    }

    @Test("a file is cut at its pauses unless the run says not to")
    func chunksAtPauses() {
        #expect(decoding(.standard).chunkingStrategy == .vad)
        #expect(decoding(WhisperDecoding(chunksAtPauses: false)).chunkingStrategy == nil)
        #expect(live(.standard).chunkingStrategy == nil)
    }

    @Test("the standard temperature keeps WhisperKit's own ladder, from 0 up to 1 by 0.2")
    func standardLadder() {
        let stock = DecodingOptions()
        for options in [decoding(.standard), live(.standard)] {
            #expect(options.temperature == stock.temperature)
            #expect(options.temperatureIncrementOnFallback == stock.temperatureIncrementOnFallback)
            #expect(options.temperatureFallbackCount == stock.temperatureFallbackCount)
        }
    }

    @Test("a chosen temperature starts the ladder there and still stops at 1", arguments: [
        (0.2, 4), (0.4, 3), (0.6, 2), (0.8, 1), (1.0, 0),
    ])
    func chosenTemperature(temperature: Double, retries: Int) {
        for options in [decoding(WhisperDecoding(temperature: temperature)), live(WhisperDecoding(temperature: temperature))] {
            #expect(abs(Double(options.temperature) - temperature) < 0.001)
            #expect(options.temperatureIncrementOnFallback == DecodingOptions().temperatureIncrementOnFallback)
            #expect(options.temperatureFallbackCount == retries)
        }
    }

    @Test("a temperature out of range is held to 0 through 1")
    func temperatureRange() {
        #expect(WhisperDecoding(temperature: -1).temperature == 0)
        #expect(WhisperDecoding(temperature: 3).temperature == 1)
    }

    @Test("the words a sampled decode draws from are WhisperKit's five unless the run picks another count")
    func samplingCandidates() {
        #expect(decoding(.standard).topK == DecodingOptions().topK)
        #expect(live(.standard).topK == DecodingOptions().topK)
        #expect(decoding(WhisperDecoding(samplingCandidates: 2)).topK == 2)
        #expect(live(WhisperDecoding(samplingCandidates: 10)).topK == 10)
        #expect(WhisperDecoding(samplingCandidates: 0).samplingCandidates == 1)
    }
}
