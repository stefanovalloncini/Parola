import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation

private actor OptionsSpy: StreamingTranscriber {
    private(set) var started: [TranscriptionOptions] = []
    private(set) var ends: [String] = []
    private var continuation: AsyncStream<StreamingEvent>.Continuation?

    func start(
        options: TranscriptionOptions,
        speakerLabeler: (any StreamingSpeakerLabeler)?,
        downloadProgress: (@Sendable (Double) -> Void)?
    ) async throws -> AsyncStream<StreamingEvent> {
        started.append(options)
        let (stream, continuation) = AsyncStream<StreamingEvent>.makeStream()
        self.continuation = continuation
        return stream
    }

    func stop() async {
        ends.append("stop")
        continuation?.finish()
    }

    func cancel() async {
        ends.append("cancel")
        continuation?.finish()
    }

    func currentModel() async -> String? { started.last?.model }
}

@MainActor
@Suite("Dictation on Parakeet", .serialized)
struct DictationParakeetTests {
    private static let v2 = "nvidia_parakeet-tdt-0.6b-v2"
    private static let v3 = "nvidia_parakeet-tdt-0.6b-v3"
    private static let turbo = "openai_whisper-large-v3_turbo"

    private func recorder(
        model: String,
        language: String?,
        streaming: Bool = true,
        installed: Set<String> = [turbo],
        resolver: (@Sendable ([String: [DictationWorkflow]]) async -> ResolvedWorkflow?)? = nil,
        spy: OptionsSpy,
        warmed: OSAllocatedUnfairLock<[String]> = .init(initialState: [])
    ) -> MicDictationRecorder {
        MicDictationRecorder(
            model: model,
            language: language,
            streamingEnabled: streaming,
            workflowResolver: resolver,
            makeStreamingSession: { spy },
            warmFallbackModel: { name in warmed.withLock { $0.append(name) } },
            chooseModel: { picked, language in
                ModelCatalog.dictationModel(picked: picked, language: language, isInstalled: { installed.contains($0) })
            }
        )
    }

    @Test("Parakeet dictation takes the streaming path, not the record-then-transcribe fallback")
    func parakeetStreams() async throws {
        let spy = OptionsSpy()
        let warmed = OSAllocatedUnfairLock<[String]>(initialState: [])
        let recorder = recorder(model: Self.v3, language: "it", spy: spy, warmed: warmed)

        try await recorder.start()

        let started = await spy.started
        #expect(started.count == 1)
        #expect(started.first?.model == Self.v3)
        #expect(started.first?.language == "it")
        #expect(warmed.withLock { $0 }.isEmpty, "the fallback session was never warmed or used")
        await recorder.stopAndDiscard()
    }

    @Test("a language Parakeet can't do runs on the installed Whisper")
    func unsupportedLanguageFallsBack() async throws {
        let spy = OptionsSpy()
        let recorder = recorder(model: Self.v2, language: "it", spy: spy)

        try await recorder.start()

        let model = await spy.started.first?.model
        #expect(model == Self.turbo)
        await recorder.stopAndDiscard()
    }

    @Test("a per-app language override that Parakeet can't do also falls back")
    func overrideFallsBack() async throws {
        let spy = OptionsSpy()
        let recorder = recorder(
            model: Self.v2, language: "en",
            resolver: { _ in ResolvedWorkflow(promptID: nil, language: "de", insertion: nil) },
            spy: spy
        )

        try await recorder.start()

        let started = await spy.started.first
        #expect(started?.model == Self.turbo)
        #expect(started?.language == "de")
        await recorder.stopAndDiscard()
    }

    @Test("with no Whisper installed the take keeps Parakeet, so the language rejection reaches the HUD")
    func noWhisperKeepsTheRejection() async throws {
        let spy = OptionsSpy()
        let recorder = recorder(model: Self.v2, language: "it", installed: [], spy: spy)

        try await recorder.start()

        let model = await spy.started.first?.model
        #expect(model == Self.v2)
        await recorder.stopAndDiscard()
    }

    @Test("streaming off, an unsupported language and no Whisper: the press fails before the mic opens")
    func fallbackRejectsBeforeTheMic() async {
        let spy = OptionsSpy()
        let recorder = recorder(model: Self.v2, language: "it", streaming: false, installed: [], spy: spy)

        await #expect(throws: (any Error).self) { try await recorder.start() }
        #expect(await spy.started.isEmpty)
    }

    @Test("Auto stays on Parakeet")
    func autoStaysOnParakeet() async throws {
        let spy = OptionsSpy()
        let recorder = recorder(model: Self.v2, language: nil, spy: spy)

        try await recorder.start()

        let started = await spy.started.first
        #expect(started?.model == Self.v2)
        #expect(started?.language == nil)
        await recorder.stopAndDiscard()
    }

    @Test("the Dictation pane line names the language and the fallback, and only when Whisper can take over")
    func paneLine() {
        func warnings(_ model: String, _ language: String?, fallback: Bool) -> [String] {
            AppModel.dictationModelWarnings(
                model: model, useStreaming: true, language: language, isInstalled: true, whisperFallbackInstalled: fallback
            )
        }
        let line = String(localized: "Parakeet can't dictate in \(LanguageDisplay.name(for: "it") ?? "it"). Whisper will be used.")
        #expect(warnings(Self.v2, "it", fallback: true) == [line])
        #expect(warnings(Self.v3, "ja", fallback: true).count == 1)
        #expect(warnings(Self.v2, "it", fallback: false).contains { $0.contains("English-only") }, "no Whisper to promise")
        let notInstalled = AppModel.dictationModelWarnings(
            model: Self.v2, useStreaming: true, language: "it", isInstalled: false, whisperFallbackInstalled: true
        )
        #expect(notInstalled == [line], "Whisper runs, so no Parakeet download is promised")
        #expect(warnings(Self.v3, "it", fallback: true).isEmpty)
        #expect(warnings(Self.v3, nil, fallback: false).isEmpty)
        #expect(warnings(Self.v2, nil, fallback: false).isEmpty, "Parakeet streams now, so no 'after processing' note")
    }

    @Test("Apple Speech still says it doesn't stream")
    func appleSpeechKeepsItsNote() throws {
        let apple = try #require(ModelCatalog.all.first { $0.engineID == .appleSpeech })
        let notes = AppModel.dictationModelWarnings(model: apple.id, useStreaming: true, language: nil, isInstalled: true)
        #expect(notes.contains { $0.contains("doesn't stream") })
    }

    @Test("the arm-time prewarm loads Parakeet, or the Whisper that will run when the language needs it")
    func prewarmCandidates() {
        func candidate(_ model: String, _ language: String?, installed: Set<String>, streaming: Bool = true) -> String? {
            AppModel.streamingPrewarmCandidate(
                model: model, language: language, useStreaming: streaming, isInstalled: { installed.contains($0) }
            )
        }
        #expect(candidate(Self.v3, "it", installed: [Self.v3]) == Self.v3)
        #expect(candidate(Self.v3, nil, installed: [Self.v3, Self.turbo]) == Self.v3)
        #expect(candidate(Self.v3, nil, installed: []) == nil, "nothing to load before the download")
        #expect(candidate(Self.v3, nil, installed: [Self.v3], streaming: false) == nil)
        #expect(candidate(Self.v2, "it", installed: [Self.v2, Self.turbo]) == Self.turbo)
        let apple = ModelCatalog.all.first { $0.engineID == .appleSpeech }?.id ?? ""
        #expect(candidate(apple, nil, installed: [apple]) == nil)
    }
}
