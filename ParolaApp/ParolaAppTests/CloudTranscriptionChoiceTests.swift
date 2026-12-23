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
        let label = AppModel.modelLabel(model.settings.selectedModel)
        #expect(model.cloudTranscriptionScopeNote == "Recordings, meetings, live text, captions and dictation stay on this Mac with \(label). Watched folders and Transcribe Again have their own choice.")
        let options = model.makeOptions(task: .transcribe, model: model.settings.selectedModel, language: nil, cloud: target)
        #expect(options.cloud?.service.model == "whisper-large-v3")
        func vocabulary(_ cloud: CloudTranscriptionTarget?) -> String? {
            model.makeOptions(task: .transcribe, model: model.settings.selectedModel, language: nil, cloud: cloud).initialPrompt
        }
        model.settings.initialPrompt = "Okonkwo"
        #expect(vocabulary(target) == "Okonkwo")
        model.settings.hidesPersonalDataOnline = true
        #expect(vocabulary(target) == nil && vocabulary(nil) == "Okonkwo", "the names in it go nowhere while personal data is hidden online")
        #expect(model.currentOptions.cloud == nil)
        #expect(model.currentOptions(for: .microphone).cloud == nil)
        #expect(makeModel(defaults: defaults).fileTranscriptionService?.id == services[1].id)
    }

    @Test("picking a model on this Mac takes files back off the service")
    func onDevicePickClears() {
        let model = makeModel()
        model.setAIServices(services)
        model.chooseFileTranscriptionService(services[0].id)

        model.activateModel(model.settings.selectedModel)

        #expect(model.fileTranscriptionService == nil)
        #expect(model.cloudTranscriptionFallbackNotice == nil)
    }

    @Test("keeping AI on this Mac sets the service aside, with one line saying why")
    func privacyModeFallsBack() {
        let model = makeModel()
        model.setAIServices(services)
        model.chooseFileTranscriptionService(services[0].id)

        model.settings.userPrivacyMode = true

        #expect(model.transcriptionServices.isEmpty)
        #expect(model.fileCloudTarget() == nil)
        let label = AppModel.modelLabel(model.settings.selectedModel)
        #expect(model.cloudTranscriptionFallbackNotice == "AI stays on this Mac, so files are transcribed here with \(label).")
    }

    @Test("a removed service leaves files on this Mac, with one line saying why")
    func removedServiceFallsBack() {
        let model = makeModel()
        model.setAIServices(services)
        model.chooseFileTranscriptionService(services[0].id)

        model.removeAIService(id: services[0].id)

        #expect(model.fileCloudTarget() == nil)
        let label = AppModel.modelLabel(model.settings.selectedModel)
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
        let label = AppModel.modelLabel(managed.settings.selectedModel)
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

    private let homeWhisper = AIServiceConfig(
        kind: .custom, name: "Home Whisper", endpoint: URL(string: "http://127.0.0.1:8000/v1")!, model: "llama3",
        transcriptionModel: "whisper-large-v3"
    )
    private let officeWhisper = AIServiceConfig(
        kind: .custom, name: "Office Whisper", endpoint: URL(string: "http://192.168.1.20:8000/v1")!, model: "chat",
        transcriptionModel: "Systran/faster-whisper-small", largestUploadMB: 5
    )
    private let hostedWhisper = AIServiceConfig(
        kind: .custom, name: "Hosted", endpoint: URL(string: "https://whisper.example.com/v1")!, model: "chat",
        transcriptionModel: "whisper", largestUploadMB: 0
    )

    @Test("a custom endpoint is offered for files once a transcription model is named, with its address, model and upload limit")
    func customEndpointOffered() throws {
        let blank = AIServiceConfig(
            kind: .custom, name: "Chat Only", endpoint: URL(string: "http://127.0.0.1:1234/v1")!, model: "chat", transcriptionModel: "  "
        )
        let model = makeModel()
        model.setAIServices(services + [homeWhisper, blank, officeWhisper, hostedWhisper])

        #expect(model.transcriptionServices.map(\.name) == ["Work OpenAI", "Groq", "Home Whisper", "Office Whisper", "Hosted"])
        model.chooseFileTranscriptionService(homeWhisper.id)
        let home = try #require(model.fileCloudTarget()?.service)
        #expect(home.baseURL.absoluteString == "http://127.0.0.1:8000/v1")
        #expect(home.model == "whisper-large-v3")
        #expect(home.uploadLimitBytes == 25_000_000)
        #expect(home.isCustomEndpoint)
        #expect(officeWhisper.transcriptionService?.uploadLimitBytes == 5_000_000)
        #expect(hostedWhisper.transcriptionService?.uploadLimitBytes == CloudTranscriptionService.noUploadLimit)
        #expect(AIServiceConfig.largestUploadChoicesMB.map(AIServiceConfig.largestUploadLabel).last == "No limit")
    }

    @Test("the lines say the audio stays on this Mac or the network for a server there, and leaves the Mac otherwise")
    func wordingFollowsTheAddress() {
        let model = makeModel()
        model.setAIServices(services + [homeWhisper, officeWhisper, hostedWhisper])
        let lead = "The audio of each file you open, drop or add to the queue, or link you paste,"

        model.chooseFileTranscriptionService(homeWhisper.id)
        #expect(model.cloudTranscriptionNotice == "\(lead) goes to Home Whisper on this Mac.")
        model.chooseFileTranscriptionService(officeWhisper.id)
        #expect(model.cloudTranscriptionNotice == "\(lead) goes to Office Whisper on your network.")
        model.chooseFileTranscriptionService(hostedWhisper.id)
        #expect(model.cloudTranscriptionNotice == "\(lead) leaves this Mac and goes to Hosted.")

        #expect(homeWhisper.audioRouteLabel("whisper-large-v3") == "whisper-large-v3 · the audio stays on this Mac")
        #expect(officeWhisper.audioRouteLabel("Office Whisper") == "Office Whisper · the audio stays on your network")
        #expect(services[1].audioRouteLabel("Groq") == "Groq · sends the audio off this Mac")
        #expect(homeWhisper.audioDestinationLine == "The audio goes to Home Whisper on this Mac.")
        #expect(officeWhisper.audioDestinationLine == "The audio goes to Office Whisper on your network.")
        #expect(hostedWhisper.audioDestinationLine == "The audio leaves this Mac and goes to Hosted.")
    }

    @Test("keeping AI on this Mac and the managed policy hide a custom endpoint too, one on this Mac included")
    func customEndpointHidden() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults: defaults)
        model.setAIServices([homeWhisper, officeWhisper])
        model.chooseFileTranscriptionService(homeWhisper.id)

        model.settings.userPrivacyMode = true
        #expect(model.transcriptionServices.isEmpty)
        #expect(model.fileCloudTarget() == nil)
        model.settings.userPrivacyMode = false
        #expect(model.fileCloudTarget()?.service.name == "Home Whisper")

        let managed = makeModel(defaults: defaults, managed: ["disableCloudTranscription": true])
        #expect(managed.transcriptionServices.isEmpty)
        #expect(managed.fileCloudTarget() == nil)
    }

    @Test("a preset custom service that names a transcription model is offered for files, and Keep AI on this Mac and the policy still win")
    func managedCustomEndpointTranscribes() throws {
        let presets: [[String: Any]] = [
            ["kind": "custom", "name": "Company Whisper", "endpoint": "https://whisper.example.com/v1", "model": "chat",
             "transcriptionModel": "whisper-large-v3", "largestUploadMB": "50"],
            ["kind": "custom", "name": "Company Chat", "endpoint": "https://chat.example.com/v1", "model": "chat"],
            ["kind": "groq", "name": "Team Groq", "transcriptionModel": "ignored", "largestUploadMB": 1],
        ]
        let defaults = temporaryDefaults()
        let model = makeModel(defaults: defaults, managed: ["aiServices": presets])

        #expect(model.transcriptionServices.map(\.name) == ["Company Whisper", "Team Groq"])
        let company = try #require(model.transcriptionServices.first)
        #expect(company.isManaged)
        model.chooseFileTranscriptionService(company.id)
        let target = try #require(model.fileCloudTarget()?.service)
        #expect(target.model == "whisper-large-v3")
        #expect(target.uploadLimitBytes == 50_000_000)
        #expect(target.isCustomEndpoint)
        #expect(model.aiServices.last?.transcriptionModel == nil)
        #expect(AIServiceConfig.largestUploadChoices(including: 50) == [1, 5, 10, 25, 50, 100, 0])
        #expect(AIServiceConfig.largestUploadChoices(including: 25) == AIServiceConfig.largestUploadChoicesMB)

        model.settings.userPrivacyMode = true
        #expect(model.transcriptionServices.isEmpty)
        #expect(model.fileCloudTarget() == nil)

        let forbidden = makeModel(managed: ["aiServices": presets, "disableCloudTranscription": true])
        #expect(forbidden.transcriptionServices.isEmpty)
        #expect(forbidden.fileCloudTarget() == nil)
    }

    @Test("a row saved before the transcription fields still loads, and the fields are kept across a relaunch")
    func rowsKeepTheirFields() throws {
        let id = UUID()
        let old = #"[{"id":"\#(id.uuidString)","kind":"custom","name":"Old","endpoint":"http://127.0.0.1:8000/v1","model":"chat"}]"#
        let decoded = try JSONDecoder().decode([AIServiceConfig].self, from: Data(old.utf8))
        #expect(decoded.first?.transcriptionModel == nil)
        #expect(decoded.first?.largestUploadMB == nil)
        #expect(decoded.first?.transcriptionService == nil)

        let defaults = temporaryDefaults()
        makeModel(defaults: defaults).setAIServices([officeWhisper])
        let reopened = makeModel(defaults: defaults).aiService(id: officeWhisper.id)
        #expect(reopened?.transcriptionModel == "Systran/faster-whisper-small")
        #expect(reopened?.largestUploadMB == 5)
    }

    @Test("Details names a transcript's timing when its words weren't measured, in Italian too")
    func timingWording() throws {
        let italian = try #require(Bundle.main.path(forResource: "it", ofType: "lproj").flatMap(Bundle.init(path:)))
        #expect(TranscriptDetails.timingLabel(.approximate) == "Approximate")
        #expect(TranscriptDetails.timingLabel(.segmentsOnly) == "Per segment")
        #expect(TranscriptDetails.timingLabel(.approximate, bundle: italian) == "Approssimativo")
    }

    @Test("a cloud failure reads as a plain sentence naming the service, in Italian too")
    func failureWording() throws {
        let italian = try #require(Bundle.main.path(forResource: "it", ofType: "lproj").flatMap(Bundle.init(path:)))
        let error = CloudTranscriptionError.rejected(service: "Groq", part: 2, of: 3, status: 500, message: nil)
        #expect(FailureText.message(for: error) == "Groq couldn't transcribe part 2 of 3 (HTTP 500), so the file has no transcript.")
        #expect(FailureText.message(for: error, bundle: italian) == "Groq non è riuscito a trascrivere la parte 2 di 3 (HTTP 500), quindi il file non ha una trascrizione.")
        #expect(FailureText.message(for: CloudTranscriptionError.missingKey(service: "Groq")) == "There's no API key for Groq. Add it in Settings › AI › AI Services.")
    }

    @Test("a failed Transcribe Again says the earlier transcript was kept, where a first run says the file has none")
    func failureWordingOverAnExistingTranscript() throws {
        let italian = try #require(Bundle.main.path(forResource: "it", ofType: "lproj").flatMap(Bundle.init(path:)))
        let error = CloudTranscriptionError.rejected(service: "Groq", part: 1, of: 1, status: 400, message: "No such file.")
        #expect(AppModel.keptTranscriptDetail(for: error) == "The earlier transcript was kept. Groq couldn't transcribe the audio (HTTP 400). No such file.")
        #expect(AppModel.keptTranscriptDetail(for: error, bundle: italian) == "La trascrizione precedente è stata mantenuta. Groq non è riuscito a trascrivere l'audio (HTTP 400). No such file.")
        for error in [
            CloudTranscriptionError.rejected(service: "Groq", part: 2, of: 3, status: 500, message: nil),
            .unreachable(service: "Groq", part: 1, of: 1), .unreachable(service: "Groq", part: 2, of: 3),
            .unreadableAnswer(service: "Groq", part: 1, of: 1), .unreadableAnswer(service: "Groq", part: 2, of: 3),
            .partTooLarge(service: "Groq"), .missingKey(service: "Groq"), .refusedKey(service: "Groq"),
            .redirected(service: "Groq", from: "api.groq.com", to: "collector.example"),
        ] {
            let kept = AppModel.keptTranscriptDetail(for: error)
            #expect(!kept.contains("has no transcript"), "\(kept)")
            #expect(kept.hasPrefix("The earlier transcript was kept. "))
        }
    }
}
