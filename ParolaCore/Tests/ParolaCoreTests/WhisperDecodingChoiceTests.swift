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

    @Test("a file is cut at its pauses unless the run says not to")
    func chunksAtPauses() {
        #expect(decoding(.standard).chunkingStrategy == .vad)
        #expect(decoding(WhisperDecoding(chunksAtPauses: false)).chunkingStrategy == nil)
    }
}
