import Foundation

struct OllamaLanguageModel: LanguageModel {
    static let defaultEndpoint = URL(string: "http://localhost:11434")!
    static let defaultModel = "llama3"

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
        self.session = session ?? ReplyReader.defaultSession
    }

    func respond(history: [ChatTurn]) async throws -> String {
        try await ReplyReader.whole { try await read(history, emit: $0) }
    }

    func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        ReplyReader.stream { try await read(history, emit: $0) }
    }

    private func read(_ history: [ChatTurn], emit: @escaping @Sendable (String) -> Void) async throws {
        do {
            try await ReplyReader(session: session, parseLine: Self.parseStreamLine).read(buildRequest(history: history), emit: emit)
        } catch ReplyReader.Failure.refused(let status, let body) {
            throw OllamaError.requestFailed(status: status, body: body)
        } catch ReplyReader.Failure.streamError(let message) {
            throw OllamaError.streamError(message: message)
        } catch ReplyReader.Failure.malformed {
            throw OllamaError.malformedResponse
        } catch where ServerAddress.isUnanswered(error) {
            throw OllamaError.unreachable(address: ServerAddress.of(endpoint))
        }
    }

    func buildRequest(history: [ChatTurn]) throws -> URLRequest {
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
            "stream": true,
            "options": ["num_ctx": contextTokens],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func parseStreamLine(_ line: String) -> ReplyPiece? {
        struct Chunk: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message?
            let done: Bool?
            let done_reason: String?
            let error: String?
        }
        guard let chunk = try? JSONDecoder().decode(Chunk.self, from: Data(line.utf8)) else { return nil }
        if let error = chunk.error { return .streamError(error) }
        let end: ReplyPiece.End? = chunk.done == true ? (chunk.done_reason == "length" ? .cutOff : .whole) : nil
        return ReplyPiece(text: chunk.message?.content ?? "", end: end)
    }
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
