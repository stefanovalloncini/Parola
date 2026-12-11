import Foundation
import ParolaCore

extension AIServiceConfig {
    /// What this service offers for transcribing a file, under the name it has here; nil when it transcribes nothing.
    /// A custom endpoint transcribes only once a transcription model is named for it.
    var transcriptionService: CloudTranscriptionService? {
        guard kind == .custom else { return kind.providerID.flatMap { CloudTranscriptionService.offered(by: $0, named: name) } }
        guard let endpoint, let transcriptionModel else { return nil }
        return CloudTranscriptionService.custom(named: name, baseURL: endpoint, model: transcriptionModel, uploadLimitBytes: uploadLimitBytes)
    }

    static let largestUploadChoicesMB = [1, 5, 10, 25, 100, 0]
    static let defaultLargestUploadMB = 25

    var uploadLimitBytes: Int {
        let megabytes = largestUploadMB ?? Self.defaultLargestUploadMB
        return megabytes > 0 ? megabytes * 1_000_000 : CloudTranscriptionService.noUploadLimit
    }

    /// The menu's sizes, with one set elsewhere, by a managed entry, in its place among them.
    static func largestUploadChoices(including current: Int) -> [Int] {
        guard !largestUploadChoicesMB.contains(current) else { return largestUploadChoicesMB }
        return (largestUploadChoicesMB.filter { $0 > 0 } + [current]).sorted() + [0]
    }

    static func largestUploadLabel(_ megabytes: Int) -> String {
        megabytes > 0 ? AppFormat.byteSize(megabytes * 1_000_000) : String(localized: "No limit")
    }

    private var audioReach: CloudAudioReach { transcriptionService?.reach ?? .internet }

    /// "<lead> · sends the audio off this Mac", or where the audio stays when the service is on this Mac or the network.
    func audioRouteLabel(_ lead: String) -> String {
        switch audioReach {
        case .internet: return String(localized: "\(lead) · sends the audio off this Mac")
        case .localNetwork: return String(localized: "\(lead) · the audio stays on your network")
        case .thisMac: return String(localized: "\(lead) · the audio stays on this Mac")
        }
    }

    /// The sentence a run that sends its audio here adds before it starts.
    var audioDestinationLine: String {
        switch audioReach {
        case .internet: return String(localized: "The audio leaves this Mac and goes to \(name).")
        case .localNetwork: return String(localized: "The audio goes to \(name) on your network.")
        case .thisMac: return String(localized: "The audio goes to \(name) on this Mac.")
        }
    }

    /// The line under the pickers while files go to this service.
    var fileAudioDestinationLine: String {
        switch audioReach {
        case .internet:
            return String(localized: "The audio of each file you open, drop or add to the queue, or link you paste, leaves this Mac and goes to \(name).")
        case .localNetwork:
            return String(localized: "The audio of each file you open, drop or add to the queue, or link you paste, goes to \(name) on your network.")
        case .thisMac:
            return String(localized: "The audio of each file you open, drop or add to the queue, or link you paste, goes to \(name) on this Mac.")
        }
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
        transcriptionService(id: UUID(uuidString: settings.cloudTranscriptionServiceRaw))
    }

    func chooseFileTranscriptionService(_ id: UUID?) {
        let raw = id?.uuidString ?? ""
        guard raw != settings.cloudTranscriptionServiceRaw else { return }
        settings.cloudTranscriptionServiceRaw = raw
    }

    func fileCloudTarget() -> CloudTranscriptionTarget? {
        cloudTarget(forService: UUID(uuidString: settings.cloudTranscriptionServiceRaw))
    }

    /// What the next file run is able to do: the service's options while one is picked, the model's otherwise.
    var fileModelCapabilities: EngineCapabilities {
        fileTranscriptionService == nil ? selectedModelCapabilities : .cloudDefaults
    }

    // MARK: - The lines beside the choice

    var cloudTranscriptionNotice: String? {
        fileTranscriptionService?.fileAudioDestinationLine
    }

    /// Everything else keeps the model on this Mac, which the picker otherwise no longer shows as chosen.
    var cloudTranscriptionScopeNote: String? {
        guard fileTranscriptionService != nil else { return nil }
        let label = AppModel.modelLabel(settings.selectedModel)
        return String(localized: "Recordings, meetings, live text, captions and dictation stay on this Mac with \(label). Watched folders and Transcribe Again have their own choice.")
    }

    /// Why a service picked for files is not used, so files run on this Mac; nil when none was picked or it is used.
    var cloudTranscriptionFallbackNotice: String? {
        guard !settings.cloudTranscriptionServiceRaw.isEmpty, fileTranscriptionService == nil else { return nil }
        return cloudFallbackLine
    }

    /// Why audio set to go to the service `id` is transcribed on this Mac instead; nil when none was set or the service is used.
    func cloudFallbackNotice(forService id: UUID?) -> String? {
        guard id != nil, transcriptionService(id: id) == nil else { return nil }
        return cloudFallbackLine
    }

    private var cloudFallbackLine: String {
        let label = AppModel.modelLabel(settings.selectedModel)
        if aiEnabled, !allowsRemoteAIServices, !managedConfiguration.policyDisablesCloudLLM {
            return String(localized: "AI stays on this Mac, so files are transcribed here with \(label).")
        }
        if allowsCloudTranscription {
            return String(localized: "The service picked for files is gone from AI Services, so files are transcribed on this Mac with \(label).")
        }
        return String(localized: "Your organization doesn't allow sending audio to an online service, so files are transcribed on this Mac with \(label).")
    }
}
