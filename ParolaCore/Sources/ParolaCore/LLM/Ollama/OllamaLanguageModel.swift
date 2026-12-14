import Foundation

struct OllamaLanguageModel: LanguageModel {
    static let defaultEndpoint = URL(string: "http://localhost:11434")!
    static let defaultModel = "llama3"

    private static let streamingSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        return URLSession(configuration: config)
    }()

    static let defaultContextTokens = 8192

    private let model: String
    private let endpoint: URL
    private let instructions: String
    private let contextTokens: Int
    private let session: URLSession

    init(
        model: String = OllamaLanguageModel.defaultModel,
        endpoint: URL = OllamaLanguageModel.defaultEndpoint,
        instructions: String = "You're a helpful assistant.",
        contextTokens: Int = OllamaLanguageModel.defaultContextTokens,
        session: URLSession? = nil
    ) {
        self.model = model
        self.endpoint = endpoint
        self.instructions = instructions
        self.contextTokens = contextTokens
        self.session = session ?? Self.streamingSession
    }

    func respond(history: [ChatTurn]) async throws -> String {
        let (request, decode) = try buildRequest(history: history, streaming: false)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: SameHostRedirects())
        } catch {
            throw naming(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw OllamaError.malformedResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw OllamaError.requestFailed(status: http.statusCode, body: body)
        }
        return try decode(data)
    }

    func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (request, _) = try buildRequest(history: history, streaming: true)
                    let (bytes, response) = try await session.bytes(for: request, delegate: SameHostRedirects())
                    guard let http = response as? HTTPURLResponse else {
                        throw OllamaError.malformedResponse
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        var body = ""
                        for try await line in bytes.lines {
                            try Task.checkCancellation()
                            body += line + "\n"
                            if body.utf8.count > 8 * 1024 { break }
                        }
                        throw OllamaError.requestFailed(status: http.statusCode, body: body)
                    }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        switch Self.parseStreamLine(line) {
                        case .text(let chunk):
                            if !chunk.isEmpty { continuation.yield(chunk) }
                        case .streamError(let message):
                            throw OllamaError.streamError(message: message)
                        case .ignore:
                            break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: naming(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func naming(_ error: any Error) -> any Error {
        ServerAddress.isUnanswered(error) ? OllamaError.unreachable(address: ServerAddress.of(endpoint)) : error
    }

    func buildRequest(prompt: String, streaming: Bool) throws -> (URLRequest, (Data) throws -> String) {
        try buildRequest(history: [ChatTurn(role: .user, text: prompt)], streaming: streaming)
    }

    func buildRequest(
        history: [ChatTurn],
        streaming: Bool
    ) throws -> (URLRequest, (Data) throws -> String) {
        var url = endpoint
        url.append(path: "api/chat")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var messages: [[String: String]] = [["role": "system", "content": instructions]]
        for turn in history {
            messages.append(["role": turn.role == .user ? "user" : "assistant", "content": turn.text])
        }
        // Ollama's default num_ctx (2048-4096 depending on version) silently clips the prompt head.
        let body: [String: Any] = [
            "model": model,
            "messages": messages,
            "stream": streaming,
            "options": ["num_ctx": contextTokens],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return (request, { data in
            struct Response: Decodable {
                struct Message: Decodable { let content: String }
                let message: Message
            }
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            return decoded.message.content
        })
    }

    static func parseStreamLine(_ line: String) -> OllamaStreamLine {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return .ignore }
        struct Chunk: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message?
            let done: Bool?
            let error: String?
        }
        guard let chunk = try? JSONDecoder().decode(Chunk.self, from: data) else { return .ignore }
        if let error = chunk.error { return .streamError(error) }
        if chunk.done == true { return .ignore }
        if let content = chunk.message?.content { return .text(content) }
        return .ignore
    }
}

enum OllamaStreamLine: Equatable, Sendable {
    case text(String)
    case streamError(String)
    case ignore
}

public enum OllamaError: Error, LocalizedError, Sendable {
    case malformedResponse
    case requestFailed(status: Int, body: String)
    case streamError(message: String)
    case unreachable(address: String)

    public var errorDescription: String? {
        switch self {
        case .malformedResponse:
            return "Ollama returned a malformed response."
        case .requestFailed(let status, _):
            return ["Ollama answered HTTP \(status).", serverMessage].compactMap { $0 }.joined(separator: " ")
        case .streamError(let message):
            return "Ollama failed mid-response: \(message)"
        case .unreachable(let address):
            return "Ollama isn't answering at \(address)."
        }
    }

    /// What Ollama said went wrong, such as a model that isn't pulled.
    public var serverMessage: String? {
        guard case .requestFailed(_, let body) = self else { return nil }
        return ServerErrorBody.message(in: body)
    }
}
