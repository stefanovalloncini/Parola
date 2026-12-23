import Foundation
import ParolaCore

/// Why an AI run gave nothing, and whether AI Settings is the way out.
struct AIFailure: Equatable {
    let message: String
    var opensSettings = false
}

extension AIFailure {
    init(_ message: String, from error: any Error) {
        self.init(message: message, opensSettings: Self.isForSettings(error))
    }

    /// A key that is missing or refused, a model that isn't there, or a service that can't be reached.
    static func isForSettings(_ error: any Error) -> Bool {
        switch error {
        case TranscriptChatSession.FailureReason.modelError(let cause): isForSettings(cause)
        case is LanguageModelFactory.Failure: true
        case CloudLLMError.missingAPIKey, CloudLLMError.unreachable, OllamaError.unreachable, OllamaError.runsOnline: true
        case CloudLLMError.requestFailed(_, let status, _), OllamaError.requestFailed(let status, _): [401, 403, 404].contains(status)
        case LocalModelError.notDownloaded, LocalModelError.loadFailed: true
        default: [.cannotConnect, .timedOut, .hostNotFound, .tlsFailed].contains(NetworkFailure(error))
        }
    }
}
