import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("Testing a prompt in Settings", .serialized)
struct PromptTestTests {
    private func makeModel() -> AppModel {
        let bootstrap = AppBootstrap(
            mode: .test,
            library: makeTempLibraryURL("prompt-test"),
            defaultsOverride: temporaryDefaults(),
            sideEffects: [],
            filePicker: SystemFilePicker(),
            enabledFeaturesOverride: Set(ParolaFeature.allCases),
            apiKeyStore: InMemoryAPIKeyStore(keys: [.openAI: "sk-test"])
        )
        return AppModel(bootstrap: bootstrap)
    }

    private func withMock<T: Sendable>(
        _ provider: MockLanguageModelStore.Provider,
        _ response: MockLanguageModelResponse,
        _ body: @MainActor () async throws -> T
    ) async throws -> T {
        try await MockLanguageModelStore.shared.withLease {
            await MockLanguageModelStore.shared.clear()
            await MockLanguageModelStore.shared.install(provider: provider, response: response)
            do {
                let value = try await body()
                await MockLanguageModelStore.shared.clear()
                return value
            } catch {
                await MockLanguageModelStore.shared.clear()
                throw error
            }
        }
    }

    private let draft = Prompt(name: "Formal", instructions: "Rewrite this formally.", isBuiltIn: false)

    @Test("the sample runs on the clean-up model and its reply comes back, with nothing saved")
    func runsAndSavesNothing() async throws {
        try await withMock(.foundation, MockLanguageModelResponse(text: "Good afternoon, everyone.")) {
            let model = makeModel()
            let before = await model.promptLibrary.userPrompts

            let result = await model.testDictationPrompt(draft, on: "hey all")

            #expect(result == PromptTestResult(text: "Good afternoon, everyone.", failed: false))
            #expect(await model.promptLibrary.userPrompts == before)
            #expect(model.dictationHistory.records.isEmpty)
        }
    }

    @Test("a service that refuses gives the clean-up's note, not the service's words")
    func refusalGivesTheNote() async throws {
        let refused = MockLanguageModelResponse(failure: MockLanguageModelFailure(code: .missingAPIKey, message: "secret detail"))
        try await withMock(.openAI, refused) {
            let model = makeModel()
            let service = AIServiceConfig(kind: .openAI, name: "Work OpenAI", endpoint: nil, model: "gpt-4o-mini")
            model.acknowledgeRemoteAI()
            model.setAIServices(model.aiServices + [service])
            model.setLanguageModel(service.choice, for: .dictationCleanup)

            let result = await model.testDictationPrompt(draft, on: "hey all")

            #expect(result == PromptTestResult(text: "Not cleaned up: Work OpenAI refused or didn't answer", failed: true))
        }
    }

    @Test("the editor offers Test only when it is given a way to run one")
    func editorOffersTest() {
        func leaves(_ editor: PromptEditor) -> [String] {
            let hosted = HostedWindow(editor, width: 520, height: 900)
            defer { hosted.close() }
            return HostedAccessibility.elements(in: hosted.host).compactMap(\.identifier)
        }
        let plain = PromptEditor(draft: PromptEditDraft(prompt: draft), onCommit: { _ in }, onDuplicate: { _ in }, onCancel: {})
        var testing = plain
        testing.onTest = { _, _ in PromptTestResult(text: "", failed: false) }
        #expect(!leaves(plain).contains { $0.hasSuffix("PromptEditor.Button.Test") })
        #expect(leaves(testing).contains { $0.hasSuffix("PromptEditor.Button.Test") })
        let first = Prompt.builtIns.first
        var builtIn = PromptEditor(draft: PromptEditDraft(viewing: first ?? draft), onCommit: { _ in }, onDuplicate: { _ in }, onCancel: {})
        builtIn.onTest = testing.onTest
        #expect(leaves(builtIn).contains { $0.hasSuffix("PromptEditor.Button.Test") })
    }
}
