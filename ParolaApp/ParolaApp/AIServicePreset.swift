import Foundation

/// A hosted or local server that speaks the OpenAI chat API, offered in Add Service with its name
/// and base URL filled in. Every preset saves as a plain `.custom` row.
enum AIServicePreset: String, CaseIterable, Sendable {
    case gemini
    case deepSeek
    case mistral
    case openRouter
    case xAI
    case lmStudio

    /// Brand names, shown as they are in every language.
    var name: String {
        switch self {
        case .gemini: return "Gemini"
        case .deepSeek: return "DeepSeek"
        case .mistral: return "Mistral"
        case .openRouter: return "OpenRouter"
        case .xAI: return "xAI"
        case .lmStudio: return "LM Studio"
        }
    }

    var baseURL: URL {
        switch self {
        case .gemini: return URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!
        case .deepSeek: return URL(string: "https://api.deepseek.com/v1")!
        case .mistral: return URL(string: "https://api.mistral.ai/v1")!
        case .openRouter: return URL(string: "https://openrouter.ai/api/v1")!
        case .xAI: return URL(string: "https://api.x.ai/v1")!
        case .lmStudio: return URL(string: "http://localhost:1234/v1")!
        }
    }

    var symbol: String {
        switch self {
        case .lmStudio: return "desktopcomputer"
        default: return "cloud"
        }
    }

    var isLocal: Bool { self == .lmStudio }

    func matches(_ url: URL) -> Bool {
        url.host()?.lowercased() == baseURL.host()?.lowercased() && url.port == baseURL.port
    }

    static func matching(_ url: URL?) -> AIServicePreset? {
        guard let url else { return nil }
        return allCases.first { $0.matches(url) }
    }

    func makeService() -> AIServiceConfig {
        AIServiceConfig(kind: .custom, name: name, endpoint: baseURL, model: "")
    }
}
