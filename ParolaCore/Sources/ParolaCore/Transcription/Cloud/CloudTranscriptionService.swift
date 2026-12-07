import Foundation

/// An online speech-to-text service a file's audio can be sent to: one of the AI services the user set up,
/// where its transcription endpoint lives, the model that answers and the largest upload it takes. It holds no key;
/// the key stays in the key store under ``provider``.
public struct CloudTranscriptionService: Sendable, Hashable {
    public let provider: CloudLLMProviderID
    public let name: String
    public let baseURL: URL
    public let model: String
    public let uploadLimitBytes: Int

    /// What a transcript made through this service carries as its model name: the service's name, then its model.
    public var transcriptModelName: String { "\(name) · \(model)" }

    /// The kinds of AI service that also transcribe audio. Both answer the OpenAI `audio/transcriptions` request.
    public static let offeringProviders: [CloudLLMProviderID] = [.openAI, .groq]

    /// What `provider` offers for transcription, under the name the user gave the service; nil for a provider
    /// that transcribes nothing.
    public static func offered(by provider: CloudLLMProviderID, named name: String? = nil) -> CloudTranscriptionService? {
        let given = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = given.flatMap { $0.isEmpty ? nil : $0 } ?? CloudLLMProviderInfo.info(for: provider)?.displayName ?? provider.rawValue
        switch provider {
        case .openAI:
            return CloudTranscriptionService(
                provider: provider, name: shown, baseURL: URL(string: "https://api.openai.com/v1")!,
                model: "whisper-1", uploadLimitBytes: 25_000_000
            )
        case .groq:
            return CloudTranscriptionService(
                provider: provider, name: shown, baseURL: URL(string: "https://api.groq.com/openai/v1")!,
                model: "whisper-large-v3", uploadLimitBytes: 25_000_000
            )
        default:
            return nil
        }
    }
}

/// Where one run sends its audio, and the store its key is read from when the run starts.
public struct CloudTranscriptionTarget: Sendable {
    public let service: CloudTranscriptionService
    let keys: any APIKeyStore

    public init(service: CloudTranscriptionService, keys: any APIKeyStore) {
        self.service = service
        self.keys = keys
    }
}

/// Why a run sent to an online service gave no transcript. Every case names the service, none quotes the audio
/// or its text, and a run that loses one part keeps none of the others.
public enum CloudTranscriptionError: LocalizedError, Sendable, Equatable {
    case missingKey(service: String)
    case refusedKey(service: String)
    case rejected(service: String, part: Int, of: Int, status: Int, message: String?)
    case unreachable(service: String, part: Int, of: Int)
    case unreadableAnswer(service: String, part: Int, of: Int)
    case partTooLarge(service: String)

    public var errorDescription: String? {
        switch self {
        case .missingKey(let service):
            return "There's no API key for \(service). Add it in Settings › AI Services."
        case .refusedKey(let service):
            return "\(service) refused the API key."
        case .rejected(let service, let part, let count, let status, let message):
            let line = "\(service) couldn't transcribe \(Self.which(part, of: count)) (HTTP \(status)), so the file has no transcript."
            return [line, message].compactMap { $0 }.joined(separator: " ")
        case .unreachable(let service, let part, let count) where count > 1:
            return "\(service) couldn't be reached while sending part \(part) of \(count), so the file has no transcript."
        case .unreachable(let service, _, _):
            return "\(service) couldn't be reached, so the file has no transcript."
        case .unreadableAnswer(let service, let part, let count) where count > 1:
            return "\(service) answered part \(part) of \(count) in a way Parola can't read, so the file has no transcript."
        case .unreadableAnswer(let service, _, _):
            return "\(service) answered in a way Parola can't read, so the file has no transcript."
        case .partTooLarge(let service):
            return "Part of the audio came out larger than \(service) accepts, so the file has no transcript."
        }
    }

    private static func which(_ part: Int, of count: Int) -> String {
        count > 1 ? "part \(part) of \(count)" : "the audio"
    }
}
