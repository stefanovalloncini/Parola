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

    /// The service files opened or dropped by hand go to; nil while they stay on this Mac.
    var fileTranscriptionService: AIServiceConfig? {
        guard let id = UUID(uuidString: cloudTranscriptionServiceRaw) else { return nil }
        return transcriptionServices.first { $0.id == id }
    }

    func chooseFileTranscriptionService(_ id: UUID?) {
        let raw = id?.uuidString ?? ""
        guard raw != cloudTranscriptionServiceRaw else { return }
        cloudTranscriptionServiceRaw = raw
    }

    /// Where a file run sends its audio; nil runs the model on this Mac. The key is read from the store when the run starts.
    func fileCloudTarget() -> CloudTranscriptionTarget? {
        guard let service = fileTranscriptionService?.transcriptionService else { return nil }
        return CloudTranscriptionTarget(service: service, keys: apiKeyStore)
    }

    /// What the next file run is able to do: the service's options while one is picked, the model's otherwise.
    var fileModelCapabilities: EngineCapabilities {
        fileTranscriptionService == nil ? selectedModelCapabilities : .cloudDefaults
    }

    // MARK: - The lines beside the choice

    var cloudTranscriptionNotice: String? {
        guard let service = fileTranscriptionService else { return nil }
        return String(localized: "The audio of each file you open or drop, or link you paste, leaves this Mac and goes to \(service.name).")
    }

    /// Everything else keeps the model on this Mac, which the picker otherwise no longer shows as chosen.
    var cloudTranscriptionScopeNote: String? {
        guard fileTranscriptionService != nil else { return nil }
        let label = AppModel.modelLabel(selectedModel)
        return String(localized: "Recordings, meetings, live text, dictation, the queue and watched folders stay on this Mac with \(label).")
    }

    /// Why a service picked for files is not used, so files run on this Mac; nil when none was picked or it is used.
    var cloudTranscriptionFallbackNotice: String? {
        guard !cloudTranscriptionServiceRaw.isEmpty, fileTranscriptionService == nil else { return nil }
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
