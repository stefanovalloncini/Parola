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
    /// A server the user named by its address: its key is the one kept for its host, and it may have none.
    public let isCustomEndpoint: Bool

    init(provider: CloudLLMProviderID, name: String, baseURL: URL, model: String, uploadLimitBytes: Int, isCustomEndpoint: Bool = false) {
        self.provider = provider
        self.name = name
        self.baseURL = baseURL
        self.model = model
        self.uploadLimitBytes = uploadLimitBytes
        self.isCustomEndpoint = isCustomEndpoint
    }

    /// What a transcript made through this service carries as its model name: the service's name, then its model.
    public var transcriptModelName: String { "\(name) · \(model)" }

    /// How far the audio travels to reach this service.
    public var reach: CloudAudioReach { CloudAudioReach(baseURL) }

    /// The upload limit of a server that sets none: parts are still cut at ten minutes.
    public static let noUploadLimit = Int.max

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

    /// An OpenAI-compatible server the user set up, sent `<baseURL>/audio/transcriptions` with `model`; nil when no
    /// model is named or the address has no host. ``noUploadLimit`` sends parts of any size.
    public static func custom(named name: String, baseURL: URL, model: String, uploadLimitBytes: Int) -> CloudTranscriptionService? {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, let slot = CloudLLMProviderID.customEndpoint(baseURL: baseURL) else { return nil }
        let given = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return CloudTranscriptionService(
            provider: slot, name: given.isEmpty ? baseURL.host() ?? model : given, baseURL: baseURL,
            model: model, uploadLimitBytes: max(1, uploadLimitBytes), isCustomEndpoint: true
        )
    }
}

/// Where a service's address puts the audio sent to it: this Mac (a loopback address), the local network (a private
/// address or a local name), or anywhere else. Only the address the user typed counts; nothing is looked up.
public enum CloudAudioReach: Sendable, Equatable {
    case thisMac
    case localNetwork
    case internet

    public init(_ url: URL) {
        let host = url.host()?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) ?? ""
        if NetworkHostPolicy.isThisMac(host: host) {
            self = .thisMac
        } else if NetworkHostPolicy.isLocalOrPrivate(host: host) {
            self = .localNetwork
        } else {
            self = .internet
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

    /// The key the run sends, nil when none is stored.
    func key() async throws -> String? {
        let key = service.isCustomEndpoint
            ? try await keys.customEndpointKey(for: service.baseURL)
            : try await keys.get(for: service.provider)
        return key.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Why a run sent to an online service gave no transcript. Every case names the service, none quotes the audio
/// or its text, and a run that loses one part keeps none of the others.
public enum CloudTranscriptionError: LocalizedError, Sendable, Equatable {
    case missingKey(service: String)
    case refusedKey(service: String)
    case rejected(service: String, part: Int, of: Int, status: Int, message: String?)
    case unreachable(service: String, part: Int, of: Int)
    case timedOut(service: String)
    case unreadableAnswer(service: String, part: Int, of: Int)
    case partTooLarge(service: String)
    case redirected(service: String, from: String, to: String)

    public var errorDescription: String? {
        switch self {
        case .missingKey(let service):
            return "There's no API key for \(service). Add it in Settings › AI › AI Services."
        case .refusedKey(let service):
            return "\(service) refused the API key."
        case .rejected(let service, let part, let count, let status, let message):
            let line = "\(service) couldn't transcribe \(Self.which(part, of: count)) (HTTP \(status)), so the file has no transcript."
            return [line, message].compactMap { $0 }.joined(separator: " ")
        case .unreachable(let service, let part, let count) where count > 1:
            return "\(service) couldn't be reached while sending part \(part) of \(count), so the file has no transcript."
        case .unreachable(let service, _, _):
            return "\(service) couldn't be reached, so the file has no transcript."
        case .timedOut(let service):
            return "\(service) took too long to answer, so the file has no transcript."
        case .unreadableAnswer(let service, let part, let count) where count > 1:
            return "\(service) answered part \(part) of \(count) in a way Parola can't read, so the file has no transcript."
        case .unreadableAnswer(let service, _, _):
            return "\(service) answered in a way Parola can't read, so the file has no transcript."
        case .partTooLarge(let service):
            return "Part of the audio came out larger than \(service) accepts, so the file has no transcript."
        case .redirected(let service, let from, let to):
            return "\(service) answered with a redirect from \(from) to \(to). Parola won't send audio to a host you didn't choose, so the file has no transcript."
        }
    }

    private static func which(_ part: Int, of count: Int) -> String {
        count > 1 ? "part \(part) of \(count)" : "the audio"
    }
}
