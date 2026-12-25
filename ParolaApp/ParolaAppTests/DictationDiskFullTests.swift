import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// A streaming-off mic whose file stopped saving partway, as a full disk does.
private actor CutShortMic: LiveAudioSource {
    nonisolated let levelMeter = LevelMeter()
    let file: URL

    init(file: URL) { self.file = file }

    func start() async throws {}
    func prepare() async throws -> URL { throw CaptureInterrupted(url: file, reason: "The disk is full.") }
    func cancel() async {}
}

extension TranscriberMockSuites {
    @Suite("A dictation take on a full disk")
    struct DictationDiskFullTests {
        private func recorder(cutting file: URL) -> MicDictationRecorder {
            let mic = CutShortMic(file: file)
            return MicDictationRecorder(
                model: "openai_whisper-large-v3_turbo", language: nil, streamingEnabled: false,
                warmFallbackModel: { _ in }, makeFallbackSource: { _ in mic }
            )
        }

        @Test("what was saved before the disk filled is transcribed and lands", .timeLimit(.minutes(1)))
        func savedPartLands() async throws {
            try await withMocksCleared([.transcriber]) {
                await installMockTranscriber(segments: [(0, 1, "what was saved")])
                let file = try makeTakeWAV("cut", prefix: RecordingScratch.dictationPrefix)
                try TestAudio.tone(seconds: 0.3, hz: 220, amplitude: 0.3, at: file)
                defer { try? FileManager.default.removeItem(at: file) }
                let recorder = recorder(cutting: file)
                try await recorder.start()

                let take = try await recorder.stopCapture()

                #expect(try await take.finalize() == "what was saved")
                #expect(await take.details().endedEarly, "the coordinator says the end is missing")
            }
        }

        @Test("a cut take that gives no text says nothing was kept, and its file is gone", .timeLimit(.minutes(1)))
        func emptyCutIsWordedTruthfully() async throws {
            try await withMocksCleared([.transcriber]) {
                await installMockTranscriber(segments: [])
                let file = try makeTakeWAV("cut-empty", prefix: RecordingScratch.dictationPrefix)
                defer { try? FileManager.default.removeItem(at: file) }
                let recorder = recorder(cutting: file)
                try await recorder.start()

                let take = try await recorder.stopCapture()

                let cut = CaptureInterrupted(url: file, reason: "The disk is full.")
                var failure: PresentedFailure?
                do {
                    _ = try await take.finalize()
                } catch let error as PresentedFailure {
                    failure = error
                }
                #expect(failure?.message == FailureText.dictationCut(cut, audioKept: false))
                #expect(!FileManager.default.fileExists(atPath: file.path))
            }
        }
    }
}
