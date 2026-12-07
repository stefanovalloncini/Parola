import Foundation
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Cloud transcription choice", .serialized)
struct CloudTranscriptionChoiceTests {

    private func makeModel(defaults: UserDefaults = temporaryDefaults(), managed: [String: Any]? = nil) -> AppModel {
        if let managed {
            defaults.set(managed, forKey: "com.apple.configuration.managed")
        }
        let bootstrap = AppBootstrap(
            mode: .test,
            library: makeTempLibraryURL("cloud-transcription"),
            defaultsOverride: defaults,
            sideEffects: [],
            filePicker: SystemFilePicker(),
            enabledFeaturesOverride: Set(ParolaFeature.allCases),
            apiKeyStore: InMemoryAPIKeyStore()
        )
        return AppModel(bootstrap: bootstrap)
    }

    private let services = [
        AIServiceConfig(kind: .openAI, name: "Work OpenAI", model: "gpt-4o-mini"),
        AIServiceConfig(kind: .groq, name: "Groq", model: "openai/gpt-oss-120b"),
        AIServiceConfig(kind: .anthropic, name: "Anthropic", model: "claude-haiku-4-5"),
        AIServiceConfig(kind: .ollama, name: "Ollama", endpoint: URL(string: "http://127.0.0.1:11434")!, model: "llama3.2"),
        AIServiceConfig(kind: .custom, name: "Mistral", endpoint: URL(string: "https://api.mistral.ai/v1")!, model: "mistral-small"),
    ]

    @Test("only the services that transcribe are offered, and files stay on this Mac until one is picked")
    func offeredAndOffByDefault() {
        let model = makeModel()
        model.setAIServices(services)

        #expect(model.transcriptionServices.map(\.name) == ["Work OpenAI", "Groq"])
        #expect(model.fileTranscriptionService == nil)
        #expect(model.fileCloudTarget() == nil)
        #expect(model.cloudTranscriptionNotice == nil)
        #expect(model.cloudTranscriptionFallbackNotice == nil)
    }

    @Test("a picked service goes into a file run's options and the line names it; recordings stay on this Mac")
    func pickedServiceGoesIntoFileRuns() throws {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults: defaults)
        model.setAIServices(services)
        model.chooseFileTranscriptionService(services[1].id)

        let target = try #require(model.fileCloudTarget())
        #expect(target.service.provider == .groq)
        #expect(target.service.name == "Groq")
        #expect(model.cloudTranscriptionNotice == "The audio of each file you open, drop or add to the queue, or link you paste, leaves this Mac and goes to Groq.")
        let label = AppModel.modelLabel(model.selectedModel)
        #expect(model.cloudTranscriptionScopeNote == "Recordings, meetings, live text, captions and dictation stay on this Mac with \(label). Watched folders and Transcribe Again have their own choice.")
        let options = model.makeOptions(task: .transcribe, model: model.selectedModel, language: nil, cloud: target)
        #expect(options.cloud?.service.model == "whisper-large-v3")
        #expect(model.currentOptions.cloud == nil)
        #expect(model.currentOptions(for: .microphone).cloud == nil)
        #expect(makeModel(defaults: defaults).fileTranscriptionService?.id == services[1].id)
    }

    @Test("picking a model on this Mac takes files back off the service")
    func onDevicePickClears() {
        let model = makeModel()
        model.setAIServices(services)
        model.chooseFileTranscriptionService(services[0].id)

        model.activateModel(model.selectedModel)

        #expect(model.fileTranscriptionService == nil)
        #expect(model.cloudTranscriptionFallbackNotice == nil)
    }

    @Test("keeping AI on this Mac sets the service aside, with one line saying why")
    func privacyModeFallsBack() {
        let model = makeModel()
        model.setAIServices(services)
        model.chooseFileTranscriptionService(services[0].id)

        model.userPrivacyMode = true

        #expect(model.transcriptionServices.isEmpty)
        #expect(model.fileCloudTarget() == nil)
        let label = AppModel.modelLabel(model.selectedModel)
        #expect(model.cloudTranscriptionFallbackNotice == "AI stays on this Mac, so files are transcribed here with \(label).")
    }

    @Test("a removed service leaves files on this Mac, with one line saying why")
    func removedServiceFallsBack() {
        let model = makeModel()
        model.setAIServices(services)
        model.chooseFileTranscriptionService(services[0].id)

        model.removeAIService(id: services[0].id)

        #expect(model.fileCloudTarget() == nil)
        let label = AppModel.modelLabel(model.selectedModel)
        #expect(model.cloudTranscriptionFallbackNotice == "The service picked for files is gone from AI Services, so files are transcribed on this Mac with \(label).")
    }

    @Test("a managed policy forbids it: nothing is offered, a stored pick falls back, with one line saying why")
    func managedPolicyForbids() {
        let defaults = temporaryDefaults()
        let first = makeModel(defaults: defaults)
        first.setAIServices(services)
        first.chooseFileTranscriptionService(services[0].id)

        let managed = makeModel(defaults: defaults, managed: ["disableCloudTranscription": true])

        #expect(managed.transcriptionServices.isEmpty)
        #expect(managed.fileCloudTarget() == nil)
        #expect(managed.visibleAIServices.count == services.count)
        let label = AppModel.modelLabel(managed.selectedModel)
        #expect(managed.cloudTranscriptionFallbackNotice == "Your organization doesn't allow sending audio to an online service, so files are transcribed on this Mac with \(label).")
    }

    @Test("a service the managed configuration presets can be picked for files too")
    func presetServiceIsOffered() throws {
        let model = makeModel(managed: ["aiServices": [["kind": "groq", "name": "Team Groq"]]])

        let preset = try #require(model.transcriptionServices.first)
        #expect(preset.name == "Team Groq")
        model.chooseFileTranscriptionService(preset.id)
        #expect(model.fileCloudTarget()?.service.name == "Team Groq")
    }

    @Test("a cloud failure reads as a plain sentence naming the service, in Italian too")
    func failureWording() throws {
        let italian = try #require(Bundle.main.path(forResource: "it", ofType: "lproj").flatMap(Bundle.init(path:)))
        let error = CloudTranscriptionError.rejected(service: "Groq", part: 2, of: 3, status: 500, message: nil)
        #expect(FailureText.message(for: error) == "Groq couldn't transcribe part 2 of 3 (HTTP 500), so the file has no transcript.")
        #expect(FailureText.message(for: error, bundle: italian) == "Groq non è riuscito a trascrivere la parte 2 di 3 (HTTP 500), quindi il file non ha una trascrizione.")
        #expect(FailureText.message(for: CloudTranscriptionError.missingKey(service: "Groq")) == "There's no API key for Groq. Add it in Settings › AI Services.")
    }
}
