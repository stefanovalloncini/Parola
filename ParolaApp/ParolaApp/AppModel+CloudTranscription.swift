import Foundation
import ParolaCore

extension AIServiceConfig {
    /// What this service offers for transcribing a file, under the name it has here; nil when it transcribes nothing.
    var transcriptionService: CloudTranscriptionService? {
        kind.providerID.flatMap { CloudTranscriptionService.offered(by: $0, named: name) }
    }
}

extension AppModel {

    // MARK: - What can be picked

    var allowsCloudTranscription: Bool {
        aiEnabled && allowsRemoteAIServices && !managedConfiguration.policyForbidsCloudTranscription
    }

    /// The AI services a file can be sent to for transcription, in the order AI Services lists them.
    var transcriptionServices: [AIServiceConfig] {
        guard allowsCloudTranscription else { return [] }
        return aiServices.filter { $0.transcriptionService != nil }
    }

    /// The service `id` names while audio may go to it; nil once it is gone from AI Services or no service may be used.
    func transcriptionService(id: UUID?) -> AIServiceConfig? {
        guard let id else { return nil }
        return transcriptionServices.first { $0.id == id }
    }

    /// Where a run set to the service `id` sends its audio; nil runs on this Mac. The key is read from the store when the run starts.
    func cloudTarget(forService id: UUID?) -> CloudTranscriptionTarget? {
        guard let service = transcriptionService(id: id)?.transcriptionService else { return nil }
        return CloudTranscriptionTarget(service: service, keys: apiKeyStore)
    }

    /// The service files opened or dropped by hand go to; nil while they stay on this Mac.
    var fileTranscriptionService: AIServiceConfig? {
        transcriptionService(id: UUID(uuidString: cloudTranscriptionServiceRaw))
    }

    func chooseFileTranscriptionService(_ id: UUID?) {
        let raw = id?.uuidString ?? ""
        guard raw != cloudTranscriptionServiceRaw else { return }
        cloudTranscriptionServiceRaw = raw
    }

    func fileCloudTarget() -> CloudTranscriptionTarget? {
        cloudTarget(forService: UUID(uuidString: cloudTranscriptionServiceRaw))
    }

    /// What the next file run is able to do: the service's options while one is picked, the model's otherwise.
    var fileModelCapabilities: EngineCapabilities {
        fileTranscriptionService == nil ? selectedModelCapabilities : .cloudDefaults
    }

    // MARK: - The lines beside the choice

    var cloudTranscriptionNotice: String? {
        guard let service = fileTranscriptionService else { return nil }
        return String(localized: "The audio of each file you open, drop or add to the queue, or link you paste, leaves this Mac and goes to \(service.name).")
    }

    /// Everything else keeps the model on this Mac, which the picker otherwise no longer shows as chosen.
    var cloudTranscriptionScopeNote: String? {
        guard fileTranscriptionService != nil else { return nil }
        let label = AppModel.modelLabel(selectedModel)
        return String(localized: "Recordings, meetings, live text, captions and dictation stay on this Mac with \(label). Watched folders and Transcribe Again have their own choice.")
    }

    /// Why a service picked for files is not used, so files run on this Mac; nil when none was picked or it is used.
    var cloudTranscriptionFallbackNotice: String? {
        guard !cloudTranscriptionServiceRaw.isEmpty, fileTranscriptionService == nil else { return nil }
        return cloudFallbackLine
    }

    /// Why audio set to go to the service `id` is transcribed on this Mac instead; nil when none was set or the service is used.
    func cloudFallbackNotice(forService id: UUID?) -> String? {
        guard id != nil, transcriptionService(id: id) == nil else { return nil }
        return cloudFallbackLine
    }

    private var cloudFallbackLine: String {
        let label = AppModel.modelLabel(selectedModel)
        if aiEnabled, !allowsRemoteAIServices, !managedConfiguration.policyDisablesCloudLLM {
            return String(localized: "AI stays on this Mac, so files are transcribed here with \(label).")
        }
        if allowsCloudTranscription {
            return String(localized: "The service picked for files is gone from AI Services, so files are transcribed on this Mac with \(label).")
        }
        return String(localized: "Your organization doesn't allow sending audio to an online service, so files are transcribed on this Mac with \(label).")
    }
}
