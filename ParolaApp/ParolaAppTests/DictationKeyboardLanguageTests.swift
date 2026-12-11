import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

private actor StartedOptionsSpy: StreamingTranscriber {
    private(set) var started: [TranscriptionOptions] = []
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

    func stop() async { continuation?.finish() }
    func cancel() async { continuation?.finish() }
    func currentModel() async -> String? { started.last?.model }
}

@MainActor
@Suite("Dictation language from the keyboard")
struct DictationKeyboardLanguageTests {
    private static let turbo = "openai_whisper-large-v3_turbo"

    private func model(defaults language: String?, keyboard: String?, matches: Bool) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("keyboard-language"))
        model.settings.selectedLanguage = language
        model.settings.dictationMatchesKeyboardLanguage = matches
        model.keyboardLanguageReader = { keyboard }
        return model
    }

    private func languageOfNextTake(
        _ model: AppModel, rule: String? = nil
    ) async throws -> String? {
        var configuration = model.pressedPipelineConfiguration()
        configuration.modelName = Self.turbo
        configuration.streamingEnabled = true
        let spy = StartedOptionsSpy()
        let resolver: (@Sendable ([String: [DictationWorkflow]]) async -> ResolvedWorkflow?)? = rule.map { language in
            { @Sendable _ in ResolvedWorkflow(promptID: nil, language: language, insertion: nil) }
        }
        let recorder = MicDictationRecorder(
            model: Self.turbo,
            language: nil,
            workflowResolver: resolver,
            makeStreamingSession: { spy },
            chooseModel: { picked, language in
                ModelCatalog.dictationModel(picked: picked, language: language, isInstalled: { _ in true })
            }
        )
        try await recorder.start(configuration: configuration)
        await recorder.stopAndDiscard()
        return await spy.started.first?.language
    }

    @Test("a take starts from the keyboard's language, then the Transcription Defaults one, and a rule for the app wins over both")
    func orderIsRuleThenKeyboardThenDefaults() async throws {
        let onKeyboard = model(defaults: "en", keyboard: "it", matches: true)
        #expect(try await languageOfNextTake(onKeyboard) == "it")
        #expect(try await languageOfNextTake(onKeyboard, rule: "de") == "de")

        #expect(try await languageOfNextTake(model(defaults: nil, keyboard: "it", matches: true)) == "it")
        #expect(try await languageOfNextTake(model(defaults: "en", keyboard: nil, matches: true)) == "en")
        #expect(try await languageOfNextTake(model(defaults: "en", keyboard: "it", matches: false)) == "en")
    }

    @Test("an input source's first language becomes a language code", arguments: [
        (["it-IT"], "it"), (["zh-Hans"], "zh"), (["en"], "en"), (["pt_BR", "en"], "pt"), ([String](), nil), ([""], nil), (["und"], nil),
    ] as [([String], String?)])
    func languageCodes(languages: [String], expected: String?) {
        #expect(KeyboardLanguage.code(from: languages) == expected)
    }

    @Test("test mode reads the flag and nothing else, and a model with no side effects reads no keyboard at all")
    func neverTheRealInputSource() throws {
        let flagged = try #require(AppBootstrap.test(from: ["Parola", "--test-mode", "--test-keyboard-language=de-DE"]))
        #expect(flagged.keyboardLanguage == "de-DE")

        let sandbox = AppModel(bootstrap: AppBootstrap(
            mode: .test, library: makeTempLibraryURL("keyboard-flag"), defaultsOverride: temporaryDefaults(),
            sideEffects: [], filePicker: TestFilePicker(), keyboardLanguage: "de-DE"
        ))
        let unflagged = AppModel(bootstrap: AppBootstrap(
            mode: .test, library: makeTempLibraryURL("keyboard-none"), defaultsOverride: temporaryDefaults(),
            sideEffects: [], filePicker: TestFilePicker()
        ))
        let skipped = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("keyboard-skipped"))

        #expect(sandbox.keyboardLanguageReader() == "de")
        #expect(unflagged.keyboardLanguageReader() == nil)
        #expect(skipped.keyboardLanguageReader() == nil)
    }
}
