import Clocks
import Foundation
import Testing
@testable import ParolaCore

@Suite("Capability guards")
struct CapabilityGuardTests {
    actor StubWhisperTranscriber: Transcriber {
        static let engineID = EngineID.whisperKit
        static let capabilities = EngineCapabilities.whisperKitDefaults
        func load(model: String) async throws {}
        func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
            Transcript(segments: [], language: "en", modelName: "stub", sourceURL: url)
        }
        func unload() async {}
        func loadedModelName() async -> String? { nil }
    }

    actor StubParakeetTranscriber: Transcriber {
        static let engineID = EngineID.parakeet
        static let capabilities = EngineCapabilities.parakeetDefaults
        func load(model: String) async throws {}
        func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
            Transcript(segments: [], language: "en", modelName: "stub", sourceURL: url)
        }
        func unload() async {}
        func loadedModelName() async -> String? { nil }
    }

    // Registered under Apple Speech's id because the session picks the engine from the model's catalog entry.
    actor StubWithoutSpeakerLabelsTranscriber: Transcriber {
        static let engineID = EngineID.appleSpeech
        static let capabilities = EngineCapabilities(
            supportedLanguages: .all,
            supportsTranslate: false,
            supportsInitialPrompt: false,
            supportsWordTimestamps: false,
            supportsDiarization: false
        )
        func load(model: String) async throws {}
        func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
            Transcript(segments: [], language: "en", modelName: "stub", sourceURL: url)
        }
        func unload() async {}
        func loadedModelName() async -> String? { nil }
    }

    struct DummyAudioSource: AudioSource {
        let url: URL
        func prepare() async throws -> URL { url }
        func cancel() async {}
    }

    private func makeSession() async -> TranscriptionSession {
        let registry = EngineRegistry()
        await registry.register(
            engineID: StubWhisperTranscriber.engineID,
            capabilities: StubWhisperTranscriber.capabilities
        ) { _ in StubWhisperTranscriber() }
        await registry.register(
            engineID: StubParakeetTranscriber.engineID,
            capabilities: StubParakeetTranscriber.capabilities
        ) { _ in StubParakeetTranscriber() }
        await registry.register(
            engineID: StubWithoutSpeakerLabelsTranscriber.engineID,
            capabilities: StubWithoutSpeakerLabelsTranscriber.capabilities
        ) { _ in StubWithoutSpeakerLabelsTranscriber() }

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-guard-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let store = ModelStore(modelsDirectory: tmpDir)
        return TranscriptionSession(modelStore: store, registry: registry, idleTimeout: 1)
    }

    @Test("Parakeet rejects Italian before attempting any download")
    func parakeetRejectsItalian() async throws {
        let session = await makeSession()
        let audio = DummyAudioSource(url: FileManager.default.temporaryDirectory.appendingPathComponent("none.wav"))

        var thrown: ParolaError?
        do {
            _ = try await session.transcribe(
                source: audio,
                options: TranscriptionOptions(model: "nvidia_parakeet-tdt-0.6b-v2", language: "it")
            )
        } catch let e as ParolaError {
            thrown = e
        }
        switch thrown {
        case .unsupportedForEngine: break
        default: Issue.record("expected unsupportedForEngine, got \(String(describing: thrown))")
        }
    }

    @Test("Whisper refuses a language code it doesn't know before any download")
    func whisperRefusesAnUnknownLanguage() async throws {
        let session = await makeSession()
        let audio = DummyAudioSource(url: FileManager.default.temporaryDirectory.appendingPathComponent("none.wav"))

        var thrown: ParolaError?
        do {
            _ = try await session.transcribe(
                source: audio,
                options: TranscriptionOptions(model: "openai_whisper-tiny", language: "zz")
            )
        } catch let e as ParolaError {
            thrown = e
        }
        guard case .unsupportedForEngine(let message) = thrown else {
            Issue.record("expected unsupportedForEngine, got \(String(describing: thrown))")
            return
        }
        #expect(message.contains("\"zz\""))
    }

    @Test("a typed language reaches Whisper as its own code")
    func typedLanguageBecomesWhisperCode() {
        #expect(WhisperLanguages.code(for: "en-US") == "en")
        #expect(WhisperLanguages.code(for: " IT ") == "it")
        #expect(WhisperLanguages.code(for: "pt_BR") == "pt")
        #expect(WhisperLanguages.code(for: "zz") == nil)
    }

    @Test("an English-only Whisper variant is named in the rejection, not the engine")
    func englishOnlyVariantIsNamedInRejection() async throws {
        let session = await makeSession()
        let audio = DummyAudioSource(url: FileManager.default.temporaryDirectory.appendingPathComponent("none.wav"))

        var message = ""
        do {
            _ = try await session.transcribe(
                source: audio,
                options: TranscriptionOptions(model: "distil-whisper_distil-large-v3", language: "it")
            )
        } catch let error as ParolaError {
            message = error.description
        }
        #expect(message.contains("Distil Whisper Large v3"))
        #expect(message.contains("distil-whisper_distil-large-v3"))
        #expect(message.contains("English"))
        #expect(message.contains("\"it\""))
        #expect(message.contains("multilingual"))
        #expect(!message.lowercased().contains("engine whisperkit"))
    }

    @Test("the rejection points at a model that can handle the requested language")
    func rejectionSuggestsAWorkingModel() async throws {
        let session = await makeSession()
        let audio = DummyAudioSource(url: FileManager.default.temporaryDirectory.appendingPathComponent("none.wav"))

        var message = ""
        do {
            _ = try await session.transcribe(
                source: audio,
                options: TranscriptionOptions(model: "nvidia_parakeet-tdt-0.6b-v2", language: "it")
            )
        } catch let error as ParolaError {
            message = error.description
        }
        let suggested = try #require(ModelCatalog.variantSupporting(language: "it", preferring: .parakeet, isInstalled: { _ in false }))
        #expect(message.contains("Parakeet TDT 0.6B v2"))
        #expect(message.contains(suggested.displayName))
        // A display name with its own parenthetical (e.g. "Apple Speech (system)") stands in for
        // the raw id; one without needs the id appended to disambiguate.
        let expectsBareID = !suggested.displayName.contains("(")
        #expect(message.contains(suggested.id) == expectsBareID)
        #expect(ModelCatalog.staticCapabilities(for: suggested)?.supportedLanguages.allows("it") == true)
    }

    @Test("variantSupporting prefers the requested engine, then the recommended model")
    func variantSupportingPrefersSameEngine() throws {
        let nothing: (String) -> Bool = { _ in false }
        #expect(ModelCatalog.variantSupporting(language: "it", preferring: .whisperKit, isInstalled: nothing)?.id
            == "openai_whisper-large-v3_turbo")
        #expect(ModelCatalog.variantSupporting(language: "en", preferring: .parakeet, isInstalled: nothing)?.id
            == "moondream_parakeet-ultra")
        #expect(ModelCatalog.variantSupporting(language: "it", preferring: .parakeet, isInstalled: nothing)?.id
            == "moondream_parakeet-ultra")
        let fallback = try #require(ModelCatalog.variantSupporting(language: "ja", preferring: .parakeet, isInstalled: nothing))
        #expect(fallback.engineID != .parakeet)
        #expect(fallback.category == .recommended)
    }

    @Test("a v2 user who also has v3 is offered the v3 on disk, not a download of Ultra")
    func variantSupportingOffersTheInstalledV3() {
        let v3 = "nvidia_parakeet-tdt-0.6b-v3"
        #expect(ModelCatalog.variantSupporting(language: "it", preferring: .parakeet, isInstalled: { $0 == v3 })?.id == v3)
        #expect(ModelCatalog.variantSupporting(language: "it", preferring: .parakeet, isInstalled: { _ in false })?.id != v3)
    }

    @Test("variantSupporting's recommended fallback prefers an installed candidate")
    func variantSupportingFallbackPrefersInstalled() throws {
        let notInstalled = try #require(ModelCatalog.variantSupporting(
            language: "ja",
            preferring: .parakeet,
            isInstalled: { _ in false }
        ))
        #expect(notInstalled.id == "openai_whisper-large-v3_turbo")

        let installed = try #require(ModelCatalog.variantSupporting(
            language: "ja",
            preferring: .parakeet,
            isInstalled: { $0 == "apple-speech-analyzer" }
        ))
        #expect(installed.id == "apple-speech-analyzer")
    }

    @Test("Parakeet rejects translate task")
    func parakeetRejectsTranslate() async throws {
        let session = await makeSession()
        let audio = DummyAudioSource(url: FileManager.default.temporaryDirectory.appendingPathComponent("none.wav"))

        var thrown: ParolaError?
        do {
            _ = try await session.transcribe(
                source: audio,
                options: TranscriptionOptions(
                    model: "nvidia_parakeet-tdt-0.6b-v2",
                    language: "en",
                    task: .translate
                )
            )
        } catch let e as ParolaError {
            thrown = e
        }
        switch thrown {
        case .unsupportedForEngine: break
        default: Issue.record("expected unsupportedForEngine, got \(String(describing: thrown))")
        }
    }

    @Test("an engine that can't label speakers rejects diarization before attempting any download")
    func engineWithoutSpeakersRejectsDiarize() async throws {
        let session = await makeSession()
        let audio = DummyAudioSource(url: FileManager.default.temporaryDirectory.appendingPathComponent("none.wav"))

        var thrown: ParolaError?
        do {
            _ = try await session.transcribe(
                source: audio,
                options: TranscriptionOptions(model: "apple-speech-analyzer", diarize: true)
            )
        } catch let e as ParolaError {
            thrown = e
        }
        switch thrown {
        case .unsupportedForEngine: break
        default: Issue.record("expected unsupportedForEngine, got \(String(describing: thrown))")
        }
    }

    @Test("an Apple Speech run with Detect speakers on is labelled instead of refused")
    func appleSpeechLabelsSpeakers() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-guard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("input.wav")
        try Data("RIFFstub".utf8).write(to: url)
        let registry = EngineRegistry()
        let response = MockTranscriberResponse(
            segments: [TranscriptSegmentSeed(start: 0, end: 1.5, text: "Hello there.")],
            language: "en", modelName: "mock"
        )
        await registry.register(
            engineID: .appleSpeech,
            capabilities: .appleSpeechDefaults,
            factory: { _ in MockTranscriber.make(response: response, clock: ImmediateClock()) }
        )
        let session = TranscriptionSession(
            modelStore: ModelStore(modelsDirectory: dir), registry: registry, observesMemoryPressure: false
        )
        await session.useDiarization { transcript, _, _ in
            var labelled = transcript
            labelled.segments = transcript.segments.map { segment in
                var segment = segment
                segment.speaker = "Speaker 1"
                return segment
            }
            return labelled
        }

        let transcript = try await session.transcribe(
            source: FileAudioSource(url: url),
            options: TranscriptionOptions(model: AppleSpeechTranscriber.syntheticModelID, diarize: true)
        )
        await session.unloadModel()

        #expect(transcript.segments.count == 1)
        #expect(transcript.segments.allSatisfy { $0.speaker == "Speaker 1" })
    }

    @Test("diarization support is declared per engine")
    func diarizationCapabilityByEngine() {
        #expect(EngineCapabilities.whisperKitDefaults.supportsDiarization)
        #expect(EngineCapabilities.parakeetDefaults.supportsDiarization)
        #expect(EngineCapabilities.appleSpeechDefaults.supportsDiarization)
    }

    @Test("English-only engine accepts language=en explicitly")
    func englishOnlyAcceptsEnglish() async {
        let caps = EngineCapabilities.parakeetDefaults
        #expect(caps.supportedLanguages.allows("en"))
    }

    @Test("Multilingual Whisper accepts auto-detect (language nil)")
    func whisperAutoDetect() async {
        let caps = EngineCapabilities.whisperKitDefaults
        #expect(caps.supportedLanguages.allows(nil))
    }

    @Test("static catalog capabilities gate language by model id, matching the warning logic")
    func staticCatalogCapabilitiesGateLanguage() {
        let parakeet = ModelCatalog.staticCapabilities(forID: "nvidia_parakeet-tdt-0.6b-v2")?.supportedLanguages
        #expect(parakeet?.allows("it") == false)
        #expect(parakeet?.allows("en") == true)
        #expect(parakeet?.allows(nil) == false)

        let whisper = ModelCatalog.staticCapabilities(forID: "openai_whisper-large-v3_turbo")?.supportedLanguages
        #expect(whisper?.allows("it") == true)

        let parakeetV3 = ModelCatalog.staticCapabilities(forID: "nvidia_parakeet-tdt-0.6b-v3")?.supportedLanguages
        #expect(parakeetV3?.allows("it") == true)
    }
}
