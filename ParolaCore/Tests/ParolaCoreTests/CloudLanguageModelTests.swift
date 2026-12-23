import Foundation
import Testing
@testable import ParolaCore
import ParolaTestSupport

@Suite("BYOK cloud language model", .tags(.networking))
struct CloudLanguageModelTests {
    @Test("OpenAI request has bearer auth, JSON body with role messages, and POSTs to /chat/completions")
    func openAIRequest() throws {
        let model = CloudLanguageModel(provider: .openAI, model: "gpt-4o-mini", apiKey: "sk-test")
        let request = try model.buildRequest(prompt: "Hello there")
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        #expect(body?["model"] as? String == "gpt-4o-mini")
        let messages = body?["messages"] as? [[String: String]]
        #expect(messages?.count == 2)
        #expect(messages?.first?["role"] == "system")
        #expect(messages?.last?["role"] == "user")
        #expect(messages?.last?["content"] == "Hello there")
    }

    @Test("Anthropic request uses x-api-key, anthropic-version header, system field, /v1/messages")
    func anthropicRequest() throws {
        let model = CloudLanguageModel(provider: .anthropic, model: "claude-haiku-4-5", apiKey: "sk-ant-test")
        let request = try model.buildRequest(prompt: "Summarize this")
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        #expect(body?["model"] as? String == "claude-haiku-4-5")
        #expect(body?["system"] is String)
        let messages = body?["messages"] as? [[String: String]]
        #expect(messages?.count == 1)
        #expect(messages?.first?["role"] == "user")
    }

    @Test("Groq points to api.groq.com OpenAI-compatible endpoint")
    func groqRequest() throws {
        let model = CloudLanguageModel(provider: .groq, model: "llama-3.3-70b-versatile", apiKey: "gsk-test")
        let request = try model.buildRequest(prompt: "Hi")
        #expect(request.url?.host == "api.groq.com")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer gsk-test")
    }

    @Test("Cerebras points to api.cerebras.ai OpenAI-compatible endpoint")
    func cerebrasRequest() throws {
        let model = CloudLanguageModel(provider: .cerebras, model: "llama-3.3-70b", apiKey: "csk-test")
        let request = try model.buildRequest(prompt: "Hi")
        #expect(request.url?.host == "api.cerebras.ai")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer csk-test")
    }

    @Test("Multi-turn history populates OpenAI messages array in order")
    func openAIMultiTurnHistory() throws {
        let model = CloudLanguageModel(provider: .openAI, apiKey: "sk-test")
        let history = [
            ChatTurn(role: .user, text: "Q1"),
            ChatTurn(role: .assistant, text: "A1"),
            ChatTurn(role: .user, text: "Q2"),
        ]
        let request = try model.buildRequest(history: history)
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        let messages = body?["messages"] as? [[String: String]]
        #expect(messages?.count == 4)
        #expect(messages?[0]["role"] == "system")
        #expect(messages?[1]["role"] == "user")
        #expect(messages?[1]["content"] == "Q1")
        #expect(messages?[2]["role"] == "assistant")
        #expect(messages?[2]["content"] == "A1")
        #expect(messages?[3]["role"] == "user")
        #expect(messages?[3]["content"] == "Q2")
    }

    @Test("Anthropic history skips system role and keeps user/assistant order")
    func anthropicMultiTurnHistory() throws {
        let model = CloudLanguageModel(provider: .anthropic, apiKey: "sk-ant-test")
        let history = [
            ChatTurn(role: .user, text: "Q1"),
            ChatTurn(role: .assistant, text: "A1"),
            ChatTurn(role: .user, text: "Q2"),
        ]
        let request = try model.buildRequest(history: history)
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        let messages = body?["messages"] as? [[String: String]]
        #expect(messages?.count == 3)
        #expect(messages?[0]["role"] == "user")
        #expect(messages?[1]["role"] == "assistant")
        #expect(messages?[2]["role"] == "user")
    }

    @Test("Streaming sets stream:true in OpenAI body")
    func openAIStreaming() throws {
        let model = CloudLanguageModel(provider: .openAI, apiKey: "sk-test")
        let request = try model.buildRequest(prompt: "Hi")
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        #expect(body?["stream"] as? Bool == true)
    }

    @Test("OpenAI stream line parser extracts delta content")
    func openAIStreamParser() {
        let line = #"data: {"choices":[{"delta":{"content":"Hello"}}]}"#
        #expect(CloudLanguageModel.parseOpenAIStreamLine(line) == .text("Hello"))
        #expect(CloudLanguageModel.parseOpenAIStreamLine("data: [DONE]\r") == ReplyPiece(end: .whole, isLast: true))
        #expect(CloudLanguageModel.parseOpenAIStreamLine("") == nil)
    }

    @Test("OpenAI stream line parser surfaces a mid-stream error frame")
    func openAIStreamParserError() {
        let line = #"data: {"error":{"message":"rate limit reached","type":"rate_limit_error"}}"#
        #expect(CloudLanguageModel.parseOpenAIStreamLine(line) == .streamError("rate limit reached"))
    }

    @Test("Anthropic stream line parser extracts content_block_delta text")
    func anthropicStreamParser() {
        let line = #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Hi"}}"#
        #expect(CloudLanguageModel.parseAnthropicStreamLine(line) == .text("Hi"))
        let ping = #"data: {"type":"ping"}"#
        #expect(CloudLanguageModel.parseAnthropicStreamLine(ping) == .ignore)
    }

    @Test("Anthropic stream line parser surfaces an SSE error event")
    func anthropicStreamParserError() {
        let line = #"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#
        #expect(CloudLanguageModel.parseAnthropicStreamLine(line) == .streamError("Overloaded"))
    }

    @Test("stream throws streamError when the provider emits an error frame after a 200")
    func streamSurfacesMidStreamError() async throws {
        let sse = [
            #"data: {"choices":[{"delta":{"content":"partial"}}]}"#,
            #"data: {"error":{"message":"overloaded"}}"#,
        ].joined(separator: "\n\n") + "\n\n"
        let handler = MockTransport.Handler { _ in .ok(body: sse) }
        let session = MockTransport.makeSession(handler: handler)
        let model = CloudLanguageModel(provider: .openAI, apiKey: "k", session: session)

        var chunks: [String] = []
        var captured: CloudLLMError?
        do {
            for try await chunk in model.stream(history: [ChatTurn(role: .user, text: "hi")]) {
                chunks.append(chunk)
            }
            Issue.record("expected stream to throw on the error frame")
        } catch let error as CloudLLMError {
            captured = error
        }
        #expect(chunks == ["partial"])
        switch captured {
        case let .streamError(provider, message)?:
            #expect(provider == .openAI)
            #expect(message.contains("overloaded"))
        default:
            Issue.record("expected .streamError, got \(String(describing: captured))")
        }
    }

    @Test("APIKeyStore (in-memory) round-trips and clears values")
    func apiKeyStoreRoundTrip() async throws {
        let store = InMemoryAPIKeyStore()
        try await store.set("sk-test", for: .openAI)
        #expect(try await store.get(for: .openAI) == "sk-test")
        try await store.set(nil, for: .openAI)
        #expect(try await store.get(for: .openAI) == nil)
    }

    @Test("Factory throws missingAPIKey when no key configured")
    func factoryMissingKey() async {
        let store = InMemoryAPIKeyStore()
        let managed = ManagedConfiguration(storage: temporaryDefaults("parola-cloud-test-"))
        var thrown: CloudLLMError?
        do {
            _ = try await LanguageModelFactory.makeBYOKCloud(provider: .openAI, keyStore: store, managed: managed)
        } catch let e as CloudLLMError {
            thrown = e
        } catch {}
        switch thrown {
        case .missingAPIKey: break
        default: Issue.record("expected missingAPIKey, got \(String(describing: thrown))")
        }
    }

    @Test("Factory throws disabledByPolicy when MDM disables cloud LLM")
    func factoryDisabledByPolicy() async throws {
        let store = InMemoryAPIKeyStore()
        try await store.set("sk-test", for: .openAI)
        let storage = temporaryDefaults("parola-cloud-test-")
        storage.set(["disableCloudLLM": true], forKey: "com.apple.configuration.managed")
        let managed = ManagedConfiguration(storage: storage)

        var thrown: CloudLLMError?
        do {
            _ = try await LanguageModelFactory.makeBYOKCloud(provider: .openAI, keyStore: store, managed: managed)
        } catch let e as CloudLLMError {
            thrown = e
        } catch {}
        switch thrown {
        case .disabledByPolicy: break
        default: Issue.record("expected disabledByPolicy, got \(String(describing: thrown))")
        }
    }

    @Test("Factory throws unsupportedProvider for unknown raw value")
    func factoryUnsupportedProvider() async throws {
        let store = InMemoryAPIKeyStore()
        try await store.set("k", for: CloudLLMProviderID("vapor-cloud"))
        let managed = ManagedConfiguration(storage: temporaryDefaults("parola-cloud-test-"))
        var thrown: CloudLLMError?
        do {
            _ = try await LanguageModelFactory.makeBYOKCloud(
                provider: CloudLLMProviderID("vapor-cloud"),
                keyStore: store,
                managed: managed
            )
        } catch let e as CloudLLMError {
            thrown = e
        } catch {}
        switch thrown {
        case .unsupportedProvider: break
        default: Issue.record("expected unsupportedProvider, got \(String(describing: thrown))")
        }
    }

    @Test("requestFailed errorDescription omits body, debugDescription includes it")
    func requestFailedErrorDescription() {
        let error = CloudLLMError.requestFailed(provider: .openAI, status: 401, body: "secret-key-leak")
        let description = error.errorDescription ?? ""
        #expect(description.contains("secret-key-leak") == false)
        #expect(description.contains("401"))
        #expect(error.debugDescription.contains("secret-key-leak"))
    }

    @Test("missingAPIKey error string does not point at a Settings UI menu")
    func missingAPIKeyErrorIsUIFree() {
        let error = CloudLLMError.missingAPIKey(.openAI)
        let description = error.errorDescription ?? ""
        #expect(description.contains("Settings") == false)
    }

    @Test("CloudLLMProviderInfo.info returns metadata for known providers and nil for unknown")
    func providerInfoLookup() {
        #expect(CloudLLMProviderInfo.info(for: .openAI)?.displayName == "OpenAI")
        #expect(CloudLLMProviderInfo.info(for: .anthropic)?.displayName == "Anthropic")
        #expect(CloudLLMProviderInfo.info(for: .groq)?.displayName == "Groq")
        #expect(CloudLLMProviderInfo.info(for: CloudLLMProviderID("unknown")) == nil)
    }

    @Test("respond decodes a 200 OpenAI body and returns the assistant message")
    func respondReturnsAssistantMessage() async throws {
        let handler = MockTransport.Handler { _ in
            .ok(body: #"{"choices":[{"message":{"content":"hello back"}}]}"#)
        }
        let session = MockTransport.makeSession(handler: handler)
        let model = CloudLanguageModel(provider: .openAI, apiKey: "k", session: session)

        let reply = try await model.respond(history: [ChatTurn(role: .user, text: "hi")])
        #expect(reply == "hello back")
    }

    @Test("a reply cut at the length limit is an error for a whole reply, and ends a stream after the text that came", arguments: [
        (CloudLLMProviderID.openAI, [
            #"data: {"choices":[{"delta":{"content":"Half a"}}]}"#,
            #"data: {"choices":[{"delta":{"content":" text"},"finish_reason":"length"}]}"#,
            "data: [DONE]",
        ]),
        (.anthropic, [
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Half a text"}}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"max_tokens","stop_sequence":null},"usage":{"output_tokens":9}}"#,
            #"data: {"type":"message_stop"}"#,
        ]),
        (.openAI, [#"{"choices":[{"message":{"content":"Half a text"},"finish_reason":"length"}]}"#]),
    ])
    func cutReply(provider: CloudLLMProviderID, lines: [String]) async throws {
        let body = lines.joined(separator: "\n\n") + "\n\n"
        let session = MockTransport.makeSession(handler: MockTransport.Handler { _ in .ok(body: body) })
        try await expectCutReply(CloudLanguageModel(provider: provider, apiKey: "k", session: session), after: "Half a text")
    }

    @Test("a reply the service stops for what it says is a failure, and nothing of the turn stays in a chat", arguments: [
        (CloudLLMProviderID.anthropic, [
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Half a text"}}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"refusal","stop_sequence":null,"stop_details":{"type":"refusal"}}}"#,
            #"data: {"type":"message_stop"}"#,
        ]),
        (.openAI, [
            #"data: {"choices":[{"delta":{"content":"Half a text"}}]}"#,
            #"data: {"choices":[{"delta":{},"finish_reason":"content_filter"}]}"#,
            "data: [DONE]",
        ]),
    ])
    func refusedPartway(provider: CloudLLMProviderID, lines: [String]) async throws {
        let body = lines.joined(separator: "\n\n") + "\n\n"
        let session = MockTransport.makeSession(handler: MockTransport.Handler { _ in .ok(body: body) })
        let model = CloudLanguageModel(provider: provider, apiKey: "k", session: session)
        let whole = await #expect(throws: CloudLLMError.self) { try await model.respond(to: "hi") }
        guard case .declined(provider)? = whole else {
            Issue.record("expected declined, got \(String(describing: whole))")
            return
        }

        let chat = TranscriptChatSession(transcript: Transcript(segments: [], language: "en", modelName: "tiny"), model: model)
        await #expect(throws: TranscriptChatSession.FailureReason.self) { for try await _ in chat.stream("Q") {} }
        #expect(await chat.history.isEmpty)
    }

    @Test("an empty reply is an error, so it can't be saved over a good one", arguments: [CloudLLMProviderID.openAI, .anthropic])
    func emptyReply(provider: CloudLLMProviderID) async throws {
        let body = #"data: {"choices":[{"delta":{"content":""},"finish_reason":"stop"}]}"# + "\n\n" + #"data: {"type":"message_stop"}"# + "\n\n"
        let session = MockTransport.makeSession(handler: MockTransport.Handler { _ in .ok(body: body) })
        let model = CloudLanguageModel(provider: provider, apiKey: "k", session: session)
        await #expect(throws: CloudLLMError.self) { try await model.respond(to: "hi") }
        await #expect(throws: CloudLLMError.self) { for try await _ in model.stream(history: [ChatTurn(role: .user, text: "hi")]) {} }
    }

    @Test("an error said as a plain string and a line that can't be read end the reply; usage, comments and reasoning don't")
    func unusualLines() {
        let parse = CloudLanguageModel.parseOpenAIStreamLine
        #expect(parse(#"data: {"error":"model crashed"}"#) == .streamError("model crashed"))
        #expect(parse(#"data: {"choices":[{"delta":{"content":"Hel"#) == ReplyPiece(end: .unreadable))
        #expect(parse(#"data: {"choices":[],"usage":{"total_tokens":9}}"#) == .ignore)
        #expect(parse(#"data: {"usage":{"total_tokens":9}}"#) == .ignore)
        #expect(parse("data:") == .ignore)
        #expect(parse(": keep-alive") == nil)
        #expect(parse(#"data: {"choices":[{"delta":{"reasoning_content":"Hm"}}]}"#) == ReplyPiece(reasons: true))
    }

    @Test("a stream that closes before the reply's end is no whole reply")
    func closedEarly() async throws {
        let body = #"data: {"choices":[{"delta":{"content":"Half a"}}]}"# + "\n\n"
        let session = MockTransport.makeSession(handler: MockTransport.Handler { _ in .ok(body: body) })
        let model = CloudLanguageModel(provider: .openAI, apiKey: "k", session: session)
        await #expect(throws: CloudLLMError.self) { try await model.respond(to: "hi") }
    }

    @Test("a service that won't stream a model is asked for the reply in one piece")
    func streamingRefused() async throws {
        let handler = MockTransport.Handler { request in
            request.isStreaming
                ? .status(400, body: #"{"error":{"message":"Your organization must be verified to stream this model.","param":"stream"}}"#)
                : .ok(body: #"{"choices":[{"message":{"content":"All of it"},"finish_reason":"stop"}]}"#)
        }
        let model = CloudLanguageModel(provider: .openAI, apiKey: "k", session: MockTransport.makeSession(handler: handler))
        #expect(try await model.respond(to: "hi") == "All of it")
        #expect(handler.requestCount == 2)
    }

    @Test("respond throws requestFailed and captures the body on 500")
    func respondCapturesBodyOn500() async throws {
        let handler = MockTransport.Handler { _ in
            .status(500, body: "internal explosion")
        }
        let session = MockTransport.makeSession(handler: handler)
        let model = CloudLanguageModel(provider: .openAI, apiKey: "k", session: session)

        var captured: CloudLLMError?
        do {
            _ = try await model.respond(history: [ChatTurn(role: .user, text: "hi")])
        } catch let error as CloudLLMError {
            captured = error
        }
        switch captured {
        case let .requestFailed(provider, status, body)?:
            #expect(provider == .openAI)
            #expect(status == 500)
            #expect(body.contains("internal explosion"))
        default:
            Issue.record("expected .requestFailed, got \(String(describing: captured))")
        }
    }

    @Test("stream walks SSE chunks from the wire and yields decoded text in order")
    func streamYieldsDecodedSSEChunks() async throws {
        let sse = [
            #"data: {"choices":[{"delta":{"content":"Hel"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"lo"}}]}"#,
            #"data: {"choices":[{"delta":{"content":" world"}}]}"#,
            "data: [DONE]",
        ].joined(separator: "\n\n") + "\n\n"
        let handler = MockTransport.Handler { _ in .ok(body: sse) }
        let session = MockTransport.makeSession(handler: handler)
        let model = CloudLanguageModel(provider: .openAI, apiKey: "k", session: session)

        var chunks: [String] = []
        for try await chunk in model.stream(history: [ChatTurn(role: .user, text: "hi")]) {
            chunks.append(chunk)
        }
        #expect(chunks == ["Hel", "lo", " world"])
    }

    @Test("stream throws requestFailed on a 5xx and includes the error body")
    func streamCapturesBodyOn500() async throws {
        let handler = MockTransport.Handler { _ in .status(503, body: "service down") }
        let session = MockTransport.makeSession(handler: handler)
        let model = CloudLanguageModel(provider: .openAI, apiKey: "k", session: session)

        var captured: CloudLLMError?
        do {
            for try await _ in model.stream(history: [ChatTurn(role: .user, text: "hi")]) {}
        } catch let error as CloudLLMError {
            captured = error
        }
        switch captured {
        case let .requestFailed(provider, status, body)?:
            #expect(provider == .openAI)
            #expect(status == 503)
            #expect(body.contains("service down"))
        default:
            Issue.record("expected .requestFailed, got \(String(describing: captured))")
        }
    }

    @Test("stream caps the harvested error body instead of accumulating it unbounded")
    func streamCapsErrorBody() async throws {
        let huge = Array(repeating: "errorline", count: 5000).joined(separator: "\n")  // ~50KB across many lines
        let handler = MockTransport.Handler { _ in .status(500, body: huge) }
        let session = MockTransport.makeSession(handler: handler)
        let model = CloudLanguageModel(provider: .openAI, apiKey: "k", session: session)

        var captured: CloudLLMError?
        do {
            for try await _ in model.stream(history: [ChatTurn(role: .user, text: "hi")]) {}
        } catch let error as CloudLLMError {
            captured = error
        }
        guard case let .requestFailed(_, status, body)? = captured else {
            Issue.record("expected requestFailed, got \(String(describing: captured))")
            return
        }
        #expect(status == 500)
        #expect(body.utf8.count <= 9 * 1024, "error body should be capped near 8KB, was \(body.utf8.count)")
    }

    @Test("respond throws tokenBudgetExceeded before any network call when history exceeds context")
    func respondRejectsOverBudget() async throws {
        let handler = MockTransport.Handler { _ in .ok(body: "{}") }
        let session = MockTransport.makeSession(handler: handler)
        let model = CloudLanguageModel(provider: .cerebras, apiKey: "k", session: session)

        let oversized = String(repeating: "x", count: 64_000 * 4 * 2)
        var captured: CloudLLMError?
        do {
            _ = try await model.respond(history: [ChatTurn(role: .user, text: oversized)])
        } catch let error as CloudLLMError {
            captured = error
        }
        switch captured {
        case .tokenBudgetExceeded: break
        default: Issue.record("expected tokenBudgetExceeded, got \(String(describing: captured))")
        }
        #expect(handler.requestCount == 0, "token-budget guard must short-circuit before any URL request")
    }
}

private extension CloudLanguageModel {
    func buildRequest(prompt: String) throws -> URLRequest {
        try buildRequest(history: [ChatTurn(role: .user, text: prompt)])
    }
}

private extension URLRequest {
    /// A URLProtocol gets the body as a stream.
    var isStreaming: Bool {
        guard let stream = httpBodyStream else { return false }
        stream.open()
        defer { stream.close() }
        let body = (try? JSONSerialization.jsonObject(with: stream)) as? [String: Any]
        return body?["stream"] as? Bool == true
    }
}

/// Asks `model` twice: for a whole reply, which has to fail as cut off, and for a stream, which has to give `text` first.
func expectCutReply(_ model: any LanguageModel, after text: String) async throws {
    await #expect(throws: ReplyCutOff.self) { try await model.respond(to: "hi") }
    var arrived = ""
    await #expect(throws: ReplyCutOff.self) {
        for try await piece in model.stream(history: [ChatTurn(role: .user, text: "hi")]) { arrived += piece }
    }
    #expect(arrived == text)
}

enum MockTransport {
    struct StoredResponse: Sendable {
        let statusCode: Int
        let body: Data
        let headers: [String: String]

        static func ok(body: String) -> StoredResponse {
            StoredResponse(statusCode: 200, body: Data(body.utf8), headers: [:])
        }
        static func status(_ status: Int, body: String) -> StoredResponse {
            StoredResponse(statusCode: status, body: Data(body.utf8), headers: [:])
        }
    }

    final class Handler: @unchecked Sendable {
        private let respond: @Sendable (URLRequest) -> StoredResponse
        private let lock = NSLock()
        private var seenRequests: [URLRequest] = []

        init(respond: @escaping @Sendable (URLRequest) -> StoredResponse) {
            self.respond = respond
        }

        func handle(_ request: URLRequest) -> StoredResponse {
            lock.lock(); defer { lock.unlock() }
            seenRequests.append(request)
            return respond(request)
        }

        var requestCount: Int {
            lock.lock(); defer { lock.unlock() }
            return seenRequests.count
        }

        var requests: [URLRequest] {
            lock.lock(); defer { lock.unlock() }
            return seenRequests
        }
    }

    nonisolated(unsafe) static var handlersByID: [UUID: Handler] = [:]
    static let lock = NSLock()

    static func makeSession(handler: Handler) -> URLSession {
        let id = UUID()
        lock.lock()
        handlersByID[id] = handler
        lock.unlock()

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockTransportProtocol.self]
        config.httpAdditionalHeaders = [MockTransportProtocol.handlerHeader: id.uuidString]
        return URLSession(configuration: config)
    }

    static func handler(for id: UUID) -> Handler? {
        lock.lock(); defer { lock.unlock() }
        return handlersByID[id]
    }
}

final class MockTransportProtocol: URLProtocol, @unchecked Sendable {
    static let handlerHeader = "X-Mock-Handler-ID"

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: handlerHeader) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let idString = request.value(forHTTPHeaderField: Self.handlerHeader),
              let id = UUID(uuidString: idString),
              let handler = MockTransport.handler(for: id) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let stored = handler.handle(request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: stored.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: stored.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stored.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

