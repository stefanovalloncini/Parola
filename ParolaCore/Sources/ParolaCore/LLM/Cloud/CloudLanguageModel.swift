import Foundation

struct CloudLanguageModel: LanguageModel {
    /// Reasoning counts toward it too, so it is well past the longest text a call is planned for
    /// (``TokenBudget/cloudMaxAnswerTokens``), and within what every model Anthropic still serves accepts.
    static let anthropicMaxTokens = 32_000

    private let provider: CloudLLMProviderID
    private let model: String
    private let apiKey: String
    private let instructions: String
    private let session: URLSession
    private let silence: ReplyReader.Silence
    /// Set for a user-supplied OpenAI-compatible server; nil for the providers we ship URLs for.
    private let baseURL: URL?

    init(
        provider: CloudLLMProviderID,
        model: String? = nil,
        apiKey: String,
        instructions: String = LanguageModelFactory.defaultInstructions,
        session: URLSession? = nil,
        silence: ReplyReader.Silence = .init()
    ) {
        self.provider = provider
        self.model = model ?? CloudLLMProviderInfo.info(for: provider)?.defaultModel ?? ""
        self.apiKey = apiKey
        self.instructions = instructions
        self.session = session ?? ReplyReader.defaultSession
        self.silence = silence
        self.baseURL = nil
    }

    init(
        openAICompatibleBaseURL baseURL: URL,
        model: String,
        apiKey: String?,
        instructions: String = LanguageModelFactory.defaultInstructions,
        session: URLSession? = nil,
        silence: ReplyReader.Silence = .init()
    ) {
        self.provider = .custom
        self.model = model
        self.apiKey = apiKey ?? ""
        self.instructions = instructions
        self.session = session ?? ReplyReader.defaultSession
        self.silence = silence
        self.baseURL = baseURL
    }

    static func isSupported(_ provider: CloudLLMProviderID) -> Bool {
        switch provider {
        case .openAI, .anthropic, .groq, .cerebras: return true
        default: return false
        }
    }

    func respond(history: [ChatTurn]) async throws -> String {
        let text = try await ReplyReader.whole { try await read(history, emit: $0) }
        guard provider != .anthropic || !text.isEmpty else { throw CloudLLMError.malformedResponse(provider: provider) }
        return text
    }

    func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        ReplyReader.stream { emit in
            do {
                try await read(history, emit: emit)
            } catch {
                if !(error is CancellationError) {
                    ParolaLog.error(.ai, "\(provider) stream failed", [.error: .error(error)])
                }
                throw error
            }
        }
    }

    private func read(_ history: [ChatTurn], emit: @escaping @Sendable (String) -> Void) async throws {
        try TokenBudget.check(history: history, system: instructions, provider: provider)
        let request = try buildRequest(history: history)
        do {
            do {
                try await reader.read(request, emit: emit)
            } catch ReplyReader.Failure.refused(let status, let body) where refusesStreaming(status: status, body: body) {
                try await reader.read(buildRequest(history: history, streaming: false), emit: emit)
            }
        } catch {
            throw named(error, at: request.url)
        }
    }

    private var reader: ReplyReader {
        provider == .anthropic
            ? ReplyReader(session: session, silence: silence, parseLine: Self.parseAnthropicStreamLine)
            : ReplyReader(session: session, silence: silence, parseLine: Self.parseOpenAIStreamLine, parseBody: Self.parseOpenAIBody)
    }

    /// OpenAI streams some models only to organizations it has verified and answers the others in one piece; a custom
    /// server may not stream at all. https://community.openai.com/t/1338294
    private func refusesStreaming(status: Int, body: String) -> Bool {
        provider != .anthropic && [400, 422, 501].contains(status) && body.localizedCaseInsensitiveContains("stream")
    }

    private func named(_ error: any Error, at url: URL?) -> any Error {
        switch error {
        case ReplyReader.Failure.refused(let status, let body):
            ParolaLog.error(.ai, "\(provider) request failed with HTTP \(status)")
            return CloudLLMError.requestFailed(provider: provider, status: status, body: body)
        case ReplyReader.Failure.streamError(let message):
            return CloudLLMError.streamError(provider: provider, message: message)
        case ReplyReader.Failure.malformed:
            return CloudLLMError.malformedResponse(provider: provider)
        default:
            guard let url, ServerAddress.isUnanswered(error) else { return error }
            return CloudLLMError.unreachable(provider: provider, address: ServerAddress.of(url))
        }
    }

    func buildRequest(history: [ChatTurn], streaming: Bool = true) throws -> URLRequest {
        if let baseURL {
            return try buildOpenAICompatibleRequest(url: baseURL.appending(path: "chat/completions"), history: history, streaming: streaming)
        }
        let address: String
        switch provider {
        case .openAI: address = "https://api.openai.com/v1/chat/completions"
        case .groq: address = "https://api.groq.com/openai/v1/chat/completions"
        case .cerebras: address = "https://api.cerebras.ai/v1/chat/completions"
        case .anthropic: return try buildAnthropicRequest(history: history)
        default: throw CloudLLMError.unsupportedProvider(provider)
        }
        return try buildOpenAICompatibleRequest(url: URL(string: address)!, history: history, streaming: streaming)
    }

    private func openAIMessages(history: [ChatTurn]) -> [[String: String]] {
        var messages: [[String: String]] = [["role": "system", "content": instructions]]
        for turn in history {
            messages.append(["role": turn.role == .user ? "user" : "assistant", "content": turn.text])
        }
        return messages
    }

    private func anthropicMessages(history: [ChatTurn]) -> [[String: String]] {
        history.map { ["role": $0.role == .user ? "user" : "assistant", "content": $0.text] }
    }

    private func buildOpenAICompatibleRequest(url: URL, history: [ChatTurn], streaming: Bool) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        var body: [String: Any] = [
            "model": model,
            "messages": openAIMessages(history: history)
        ]
        if streaming { body["stream"] = true }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func buildAnthropicRequest(history: [ChatTurn]) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let body: [String: Any] = [
            "model": model,
            "max_tokens": Self.anthropicMaxTokens,
            "system": instructions,
            "messages": anthropicMessages(history: history),
            "stream": true
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    // MARK: - Reading replies

    private struct ErrorInfo: Decodable { let message: String? }

    /// What follows `data:`; nil for a line that carries none.
    private static func payload(of line: String) -> Data? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return nil }
        return Data(trimmed.dropFirst("data:".count).trimmingCharacters(in: .whitespaces).utf8)
    }

    private static func end(finishReason: String?) -> ReplyPiece.End? {
        guard let finishReason, !finishReason.isEmpty else { return nil }
        return finishReason == "length" ? .cutOff : .whole
    }

    static func parseOpenAIStreamLine(_ line: String) -> ReplyPiece? {
        guard let payload = payload(of: line) else { return nil }
        if payload == Data("[DONE]".utf8) { return ReplyPiece(end: .whole) }
        struct Chunk: Decodable {
            struct Choice: Decodable {
                struct Delta: Decodable { let content: String? }
                let delta: Delta?
                let finish_reason: String?
            }
            let choices: [Choice]?
            let error: ErrorInfo?
        }
        guard let chunk = try? JSONDecoder().decode(Chunk.self, from: payload) else { return .ignore }
        if let error = chunk.error { return .streamError(error.message ?? "stream error") }
        guard let choice = chunk.choices?.first else { return .ignore }
        return ReplyPiece(text: choice.delta?.content ?? "", end: end(finishReason: choice.finish_reason))
    }

    /// The reply of a server that sent it in one piece; nil when it isn't one.
    static func parseOpenAIBody(_ data: Data) -> ReplyPiece? {
        struct Body: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
                let finish_reason: String?
            }
            let choices: [Choice]?
            let error: ErrorInfo?
        }
        guard let body = try? JSONDecoder().decode(Body.self, from: data) else { return nil }
        if let error = body.error { return .streamError(error.message ?? "stream error") }
        guard let choice = body.choices?.first else { return nil }
        let end = end(finishReason: choice.finish_reason) ?? .whole
        guard choice.message.content != nil || end == .cutOff else { return nil }
        return ReplyPiece(text: choice.message.content ?? "", end: end)
    }

    static func parseAnthropicStreamLine(_ line: String) -> ReplyPiece? {
        guard let payload = payload(of: line) else { return nil }
        struct Event: Decodable {
            struct Delta: Decodable {
                let text: String?
                let stop_reason: String?
            }
            let type: String
            let delta: Delta?
            let error: ErrorInfo?
        }
        guard let event = try? JSONDecoder().decode(Event.self, from: payload) else { return .ignore }
        switch event.type {
        case "error":
            return .streamError(event.error?.message ?? "stream error")
        case "content_block_delta":
            return .text(event.delta?.text ?? "")
        case "message_delta":
            return ["max_tokens", "model_context_window_exceeded"].contains(event.delta?.stop_reason) ? ReplyPiece(end: .cutOff) : .ignore
        case "message_stop":
            return ReplyPiece(end: .whole)
        default:
            return .ignore
        }
    }
}
