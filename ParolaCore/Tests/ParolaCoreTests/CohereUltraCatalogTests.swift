import FluidAudio
import Foundation
import Testing
@testable import ParolaCore

@Suite("Cohere Transcribe and Parakeet Ultra in the catalog")
struct CohereUltraCatalogTests {
    private static let cohere = "cohere_transcribe-2.0-nano"
    private static let ultra = "moondream_parakeet-ultra"
    private static let v3 = "nvidia_parakeet-tdt-0.6b-v3"
    private static let v2 = "nvidia_parakeet-tdt-0.6b-v2"
    private static let turbo = "openai_whisper-large-v3_turbo"
    private static let apple = "apple-speech-analyzer"
    private static let unmanaged = ManagedConfiguration(plistOverride: [:])

    @Test("Cohere Transcribe 2.0 Nano is its own engine, speaks 14 languages, and is pinned to one commit of the q8 files")
    func cohereEntry() throws {
        let entry = try #require(ModelCatalog.variant(id: Self.cohere))
        #expect(entry.engineID == .cohere)
        #expect(entry.category == .mostAccurate)
        #expect(entry.languageScope == .only(["ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"]))
        let source = entry.downloadSource
        #expect(source.huggingFaceRepo == "FluidInference/cohere-transcribe-2.0-nano-coreml")
        #expect(source.installDirectory == "FluidInference/cohere-transcribe-2.0-nano-coreml")
        let pin = try #require(source.pin)
        #expect(pin.revision == "79acae34e5ca9a7f6c21615788db8fd67305423e")
        #expect(pin.include == [
            "q8/alignment_tokenizer.json", "q8/cohere_alignment_head.mlmodelc/", "q8/cohere_decoder_cache_external_v4.mlmodelc/",
            "q8/cohere_encoder_v3.mlmodelc/", "q8/vocab.json",
        ])
        #expect(entry.sizeBytes == 585_262_001)
    }

    @Test("Parakeet Ultra runs on the Parakeet engine in v3's 25 languages, from FluidAudio's folder, at one commit")
    func ultraEntry() throws {
        let entry = try #require(ModelCatalog.variant(id: Self.ultra))
        #expect(entry.engineID == .parakeet)
        #expect(entry.category == .fastest)
        #expect(entry.languageScope == .only(ParakeetLanguages.v3))
        #expect(entry.downloadSource.installDirectory == "FluidInference/parakeet-ultra")
        let pin = try #require(entry.downloadSource.pin)
        #expect(pin.revision == "95eaa59a39d4394f047a4dc5cce480388a60d1b6")
        #expect(pin.include == [
            "Decoder.mlmodelc/", "Encoder.mlmodelc/", "JointDecisionv3.mlmodelc/", "Preprocessor.mlmodelc/", "parakeet_vocab.json",
        ])
        #expect(try ParakeetTranscriber.modelVersion(for: Self.ultra) == .ultra)
    }

    @Test("neither new model is recommended, so the default stays Whisper turbo, then Apple Speech")
    func defaultsDoNotChange() {
        let both: Set<String> = [Self.cohere, Self.ultra]
        #expect(ModelCatalog.defaultModelID(configuration: Self.unmanaged, isInstalled: { both.contains($0) }) == Self.apple)
        #expect(ModelCatalog.defaultModelID(configuration: Self.unmanaged, isInstalled: { both.union([Self.turbo]).contains($0) }) == Self.turbo)
    }

    @Test("the pickers offer Ultra for a download and list v3 and v2 only where they are installed")
    func ultraReplacesV3InThePickers() {
        let fresh = ModelCatalog.listedVariants(configuration: Self.unmanaged, isInstalled: { _ in false }).map(\.id)
        #expect(fresh.contains(Self.ultra))
        #expect(fresh.contains(Self.cohere))
        #expect(!fresh.contains(Self.v3))
        #expect(!fresh.contains(Self.v2))

        let upgraded = ModelCatalog.listedVariants(configuration: Self.unmanaged, isInstalled: { $0 == Self.v3 }).map(\.id)
        #expect(upgraded.contains(Self.v3))
        #expect(upgraded.contains(Self.ultra))
    }

    @Test("a managed default that names v3 keeps it listed before it is downloaded")
    func managedDefaultKeepsV3Listed() {
        let managed = ManagedConfiguration(plistOverride: ["defaultModel": Self.v3])
        #expect(ModelCatalog.listedVariants(configuration: managed, isInstalled: { _ in false }).map(\.id).contains(Self.v3))
        #expect(!ModelCatalog.listedVariants(configuration: managed, isInstalled: { _ in false }).map(\.id).contains(Self.v2))
    }

    @Test("Cohere never streams: no take, no dictation, no captions; Ultra streams as v3 does")
    func streamingTable() {
        for purpose in [StreamingPurpose.take, .dictation, .captions] {
            #expect(!ModelCatalog.canStream(id: Self.cohere, for: purpose), "\(purpose)")
            #expect(ModelCatalog.canStream(id: Self.ultra, for: purpose) == ModelCatalog.canStream(id: Self.v3, for: purpose), "\(purpose)")
        }
        #expect(!ModelCatalog.canPreviewTake(id: Self.cohere, language: "it"))
        #expect(ModelCatalog.canPreviewTake(id: Self.ultra, language: "it"))
    }

    private func liveText(
        transcription: String, language: String? = nil, picked: String = "", translates: Bool = false, installed: Set<String>
    ) -> String {
        ModelCatalog.liveTextModel(
            picked: picked, transcriptionModel: transcription, language: language, translatesToEnglish: translates,
            preferredLanguage: "en", configuration: Self.unmanaged, isInstalled: { installed.contains($0) }
        ).model
    }

    @Test("Automatic live text prefers Ultra, then v3, then v2 for English, each only once installed")
    func liveTextPrefersUltra() {
        let all: Set<String> = [Self.turbo, Self.ultra, Self.v3, Self.v2]
        #expect(liveText(transcription: Self.turbo, installed: all) == Self.ultra)
        #expect(liveText(transcription: Self.turbo, installed: all.subtracting([Self.ultra])) == Self.v3)
        #expect(liveText(transcription: Self.turbo, language: "en", installed: [Self.turbo, Self.v2]) == Self.v2)
        #expect(liveText(transcription: Self.turbo, language: "ja", installed: all) == Self.turbo)
        #expect(liveText(transcription: Self.turbo, installed: [Self.turbo]) == Self.turbo)
    }

    @Test("live text never runs on Cohere: an installed Parakeet stands in, then the default model")
    func liveTextNeverPicksCohere() {
        #expect(liveText(transcription: Self.cohere, installed: [Self.cohere, Self.ultra, Self.turbo]) == Self.ultra)
        #expect(liveText(transcription: Self.cohere, installed: [Self.cohere, Self.v3]) == Self.v3)
        #expect(liveText(transcription: Self.cohere, installed: [Self.cohere, Self.turbo]) == Self.turbo)
        #expect(liveText(transcription: Self.cohere, installed: [Self.cohere]) == Self.apple)
        #expect(liveText(transcription: Self.cohere, translates: true, installed: [Self.cohere, Self.ultra, Self.turbo]) == Self.turbo)
        let picked = ModelCatalog.liveTextModel(
            picked: Self.cohere, transcriptionModel: Self.turbo, language: nil, translatesToEnglish: false,
            preferredLanguage: "en", configuration: Self.unmanaged, isInstalled: { _ in true }
        )
        #expect(picked.model != Self.cohere)
        #expect(picked.pickedWasGone)
    }

    private func dictation(_ picked: String, _ language: String?, installed: Set<String>) -> DictationModelChoice {
        ModelCatalog.dictationModel(picked: picked, language: language, configuration: Self.unmanaged, isInstalled: { installed.contains($0) })
    }

    @Test("dictation never runs on Cohere: Ultra, then v3, then v2 for English, then the default model")
    func dictationNeverPicksCohere() {
        #expect(dictation(Self.cohere, "it", installed: [Self.cohere, Self.ultra, Self.v3, Self.turbo]).model == Self.ultra)
        #expect(dictation(Self.cohere, nil, installed: [Self.cohere, Self.v3, Self.turbo]).model == Self.v3)
        #expect(dictation(Self.cohere, "en", installed: [Self.cohere, Self.v2]).model == Self.v2)
        #expect(dictation(Self.cohere, "it", installed: [Self.cohere, Self.v2, Self.turbo]).model == Self.turbo)
        #expect(dictation(Self.cohere, "it", installed: [Self.cohere]).model == Self.apple)
        #expect(dictation(Self.ultra, "it", installed: [Self.ultra]) == .init(model: Self.ultra, replacedParakeet: false))
        #expect(dictation(Self.ultra, "ja", installed: [Self.ultra, Self.turbo]) == .init(model: Self.turbo, replacedParakeet: true))
    }

    @Test("Cohere takes no Words list, gives word timings for speakers, and refuses translation")
    func cohereCapabilities() throws {
        let caps = try #require(ModelCatalog.staticCapabilities(forID: Self.cohere))
        #expect(!caps.supportsInitialPrompt)
        #expect(caps.supportsWordTimestamps)
        #expect(caps.supportsDiarization)
        #expect(!caps.supportsTranslate)
        #expect(caps.supportedLanguages.allows("it"))
        #expect(!caps.supportedLanguages.allows("ru"))
        #expect(EngineCapabilities.cohereDefaults.supportedLanguages == .only(CohereLanguages.transcribe2))
    }

    private actor StubCohere: Transcriber {
        static let engineID = EngineID.cohere
        static let capabilities = EngineCapabilities.cohereDefaults
        private(set) var loads = 0
        func load(model: String) async throws { loads += 1 }
        func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
            Transcript(segments: [], language: options.language ?? "en", modelName: "stub", sourceURL: url)
        }
        func unload() async {}
        func loadedModelName() async -> String? { nil }
    }

    private struct NoAudio: ParolaCore.AudioSource {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("none.wav")
        func prepare() async throws -> URL { url }
        func cancel() async {}
    }

    @Test("a language outside the 14 is refused before anything loads, naming the model")
    func languageOutsideTheFourteenIsRefused() async throws {
        let stub = StubCohere()
        let registry = EngineRegistry()
        await registry.register(engineID: .cohere, capabilities: StubCohere.capabilities) { _ in stub }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("parola-cohere-refusal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = TranscriptionSession(modelStore: ModelStore(modelsDirectory: directory), registry: registry, idleTimeout: 1)

        let thrown = await #expect(throws: ParolaError.self) {
            _ = try await session.transcribe(source: NoAudio(), options: TranscriptionOptions(model: Self.cohere, language: "ru"))
        }
        let message: String? = if case .unsupportedForEngine(let text) = thrown { text } else { nil }
        #expect(message?.contains("Cohere Transcribe 2.0 Nano") == true, Comment(rawValue: String(describing: thrown)))
        #expect(await stub.loads == 0)
    }

    @Test("the picker's language reaches Cohere as its own code, and Auto as nil so the model hears it")
    func languageHandOff() {
        #expect(CohereTranscriber.cohereLanguage(nil) == nil)
        #expect(CohereTranscriber.cohereLanguage("IT") == .italian)
        #expect(CohereTranscriber.cohereLanguage("zh") == .chinese)
        #expect(CohereTranscriber.cohereLanguage("ru") == nil)
    }
}
