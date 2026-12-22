import Foundation

public struct CloudLLMProviderID: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init?(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    public static let openAI = CloudLLMProviderID("openai")
    public static let anthropic = CloudLLMProviderID("anthropic")
    public static let groq = CloudLLMProviderID("groq")
    public static let cerebras = CloudLLMProviderID("cerebras")
    /// The shared key slot every user-supplied OpenAI-compatible endpoint used before keys were
    /// kept per host. It has no built-in URL, so it stays out of `allKnown`.
    public static let custom = CloudLLMProviderID("custom")

    /// The key slot for the OpenAI-compatible server at `baseURL`: one per host, so two services
    /// never share a key. Nil when the URL has no host.
    public static func customEndpoint(baseURL: URL) -> CloudLLMProviderID? {
        guard let host = baseURL.host()?.lowercased(), !host.isEmpty else { return nil }
        return CloudLLMProviderID("custom.\(host)")
    }

    public static let allKnown: [CloudLLMProviderID] = [.openAI, .anthropic, .groq, .cerebras]
}

public struct CloudLLMProviderInfo: Sendable, Hashable {
    public let id: CloudLLMProviderID
    public let displayName: String
    public let defaultModel: String
    public let keychainAccount: String
    public let apiKeyPlaceholder: String
    public let contextWindowTokens: Int

    public static let openAI = CloudLLMProviderInfo(
        id: .openAI,
        displayName: "OpenAI",
        defaultModel: "gpt-4o-mini",
        keychainAccount: "app.parola.cloudllm.openai",
        apiKeyPlaceholder: "sk-…",
        contextWindowTokens: 128_000
    )
    public static let anthropic = CloudLLMProviderInfo(
        id: .anthropic,
        displayName: "Anthropic",
        defaultModel: "claude-haiku-4-5",
        keychainAccount: "app.parola.cloudllm.anthropic",
        apiKeyPlaceholder: "sk-ant-…",
        contextWindowTokens: 200_000
    )
    public static let groq = CloudLLMProviderInfo(
        id: .groq,
        displayName: "Groq",
        defaultModel: "openai/gpt-oss-120b",
        keychainAccount: "app.parola.cloudllm.groq",
        apiKeyPlaceholder: "gsk_…",
        contextWindowTokens: 128_000
    )
    public static let cerebras = CloudLLMProviderInfo(
        id: .cerebras,
        displayName: "Cerebras",
        defaultModel: "gpt-oss-120b",
        keychainAccount: "app.parola.cloudllm.cerebras",
        apiKeyPlaceholder: "csk-…",
        contextWindowTokens: 64_000
    )

    public static func info(for id: CloudLLMProviderID) -> CloudLLMProviderInfo? {
        switch id {
        case .openAI: return .openAI
        case .anthropic: return .anthropic
        case .groq: return .groq
        case .cerebras: return .cerebras
        default: return nil
        }
    }
}

public enum CloudLLMError: LocalizedError, Sendable {
    case missingAPIKey(CloudLLMProviderID)
    case requestFailed(provider: CloudLLMProviderID, status: Int, body: String)
    case streamError(provider: CloudLLMProviderID, message: String)
    /// The service refused the request, or stopped its reply partway for what it says.
    case declined(provider: CloudLLMProviderID)
    case malformedResponse(provider: CloudLLMProviderID)
    case unsupportedProvider(CloudLLMProviderID)
    case disabledByPolicy
    case tokenBudgetExceeded(provider: CloudLLMProviderID, used: Int, limit: Int)
    case unreachable(provider: CloudLLMProviderID, address: String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let id):
            return "No API key configured for \(id)."
        case .requestFailed(let id, let status, _) where status == 401 || status == 403:
            return "\(Self.name(id)) refused the API key (HTTP \(status))."
        case .requestFailed(let id, let status, _):
            return ["\(Self.name(id)) answered HTTP \(status).", serverMessage].compactMap { $0 }.joined(separator: " ")
        case .streamError(let id, let message):
            return "\(Self.name(id)) failed mid-response: \(message)"
        case .declined(let id):
            return "\(Self.name(id)) wouldn't answer this request."
        case .malformedResponse(let id):
            return "\(Self.name(id)) returned a malformed response."
        case .unsupportedProvider(let id):
            return "Unsupported cloud provider: \(id)."
        case .disabledByPolicy:
            return "Cloud LLMs are disabled by your organization."
        case .tokenBudgetExceeded(let id, let used, let limit):
            return "Transcript is too long for \(id) (\(used) tokens, limit \(limit))."
        case .unreachable(let id, let address):
            return "\(Self.name(id)) isn't answering at \(address)."
        }
    }

    /// What the server said went wrong, when its body says it in a shape we know. Nil for a refused key:
    /// some servers quote part of the key back.
    public var serverMessage: String? {
        guard case .requestFailed(_, let status, let body) = self, status != 401, status != 403 else { return nil }
        return ServerErrorBody.message(in: body)
    }

    /// A user's own OpenAI-compatible server has no name here; the error copy calls it the server.
    private static func name(_ id: CloudLLMProviderID) -> String {
        CloudLLMProviderInfo.info(for: id)?.displayName ?? (id == .custom ? "The server" : id.rawValue)
    }

    public var debugDescription: String {
        switch self {
        case .requestFailed(let id, let status, let body):
            return "\(id) request failed (HTTP \(status)): \(body)"
        default:
            return errorDescription ?? "Cloud LLM error"
        }
    }
}

/// The error text in a refused request's body: OpenAI-compatible and Anthropic servers send
/// `{"error": {"message": …}}`, Ollama `{"error": "…"}`.
enum ServerErrorBody {
    static func message(in body: String) -> String? {
        guard let data = body.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        let raw = (object["error"] as? [String: Any])?["message"] as? String ?? object["error"] as? String
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text.count > 200 ? String(text.prefix(200)) + "…" : text
    }
}
