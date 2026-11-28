import Foundation

public struct ChatTurn: Sendable, Hashable {
    public enum Role: String, Sendable, Hashable {
        case user
        case assistant
    }

    public let role: Role
    public let text: String

    public init(role: Role, text: String) {
        self.role = role
        self.text = text
    }
}

public protocol LanguageModel: Sendable {
    func respond(history: [ChatTurn]) async throws -> String
    func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error>
}

public extension LanguageModel {
    func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let text = try await respond(history: history)
                    try Task.checkCancellation()
                    continuation.yield(text)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func respond(to prompt: String) async throws -> String {
        try await respond(history: [ChatTurn(role: .user, text: prompt)])
    }
}

public extension ChatTurn {
    init(_ message: ChatMessage) {
        let role: Role
        switch message.role {
        case .user: role = .user
        case .assistant: role = .assistant
        }
        self.init(role: role, text: message.text)
    }
}

/// How a model server is named when it never answers: the host and port it was asked at.
enum ServerAddress {
    static func of(_ url: URL) -> String {
        guard let host = url.host(), !host.isEmpty else { return url.absoluteString }
        guard let port = url.port else { return host }
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    static func isUnanswered(_ error: any Error) -> Bool {
        switch NetworkFailure(error) {
        case .cannotConnect, .timedOut: return true
        default: return false
        }
    }
}
