import Foundation
import Testing
@testable import ParolaCore

@Suite("Ollama language model")
struct OllamaLanguageModelTests {
    @Test("request POSTs to /api/chat on the configured endpoint")
    func endpoint() throws {
        let model = OllamaLanguageModel(model: "llama3", endpoint: URL(string: "http://localhost:11434")!)
        let request = try model.buildRequest(prompt: "Hello")
        #expect(request.url?.absoluteString == "http://localhost:11434/api/chat")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test("request body has model, messages, stream=true, and the system instruction")
    func bodyShape() throws {
        let model = OllamaLanguageModel(model: "llama3", instructions: "act sharp")
        let request = try model.buildRequest(prompt: "Hi there")
        let json = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        #expect(json?["model"] as? String == "llama3")
        #expect(json?["stream"] as? Bool == true)
        let messages = json?["messages"] as? [[String: String]]
        #expect(messages?.count == 2)
        #expect(messages?.first?["role"] == "system")
        #expect(messages?.first?["content"] == "act sharp")
        #expect(messages?.last?["role"] == "user")
        #expect(messages?.last?["content"] == "Hi there")
    }

    @Test("request body carries options.num_ctx defaulting to 8192")
    func numCtxDefault() throws {
        let model = OllamaLanguageModel(model: "llama3")
        let request = try model.buildRequest(prompt: "Hi")
        let json = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        let options = json?["options"] as? [String: Any]
        #expect(options?["num_ctx"] as? Int == 8192)
    }

    @Test("contextTokens init parameter overrides num_ctx")
    func numCtxOverride() throws {
        let model = OllamaLanguageModel(model: "llama3", contextTokens: 16384)
        let request = try model.buildRequest(prompt: "Hi")
        let json = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        let options = json?["options"] as? [String: Any]
        #expect(options?["num_ctx"] as? Int == 16384)
    }

    @Test("a reply that ran out of room is an error for a whole reply, and ends a stream after the text that came")
    func cutReply() async throws {
        let lines = [
            #"{"message":{"role":"assistant","content":"Half a"},"done":false}"#,
            #"{"message":{"role":"assistant","content":" text"},"done":true,"done_reason":"length"}"#,
        ].joined(separator: "\n") + "\n"
        let session = MockTransport.makeSession(handler: MockTransport.Handler { _ in .ok(body: lines) })
        try await expectCutReply(OllamaLanguageModel(model: "llama3", session: session), after: "Half a text")
    }

    @Test("multi-turn history maps to alternating user/assistant messages")
    func multiTurn() throws {
        let model = OllamaLanguageModel(model: "llama3")
        let history = [
            ChatTurn(role: .user, text: "Q1"),
            ChatTurn(role: .assistant, text: "A1"),
            ChatTurn(role: .user, text: "Q2"),
        ]
        let request = try model.buildRequest(history: history)
        let json = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        let messages = json?["messages"] as? [[String: String]]
        #expect(messages?.count == 4)
        #expect(messages?[0]["role"] == "system")
        #expect(messages?[1]["role"] == "user")
        #expect(messages?[2]["role"] == "assistant")
        #expect(messages?[3]["role"] == "user")
    }

    @Test("the last line's text counts, and ends the reply")
    func lastLine() {
        let payload = "{\"message\": {\"role\": \"assistant\", \"content\": \"hello world\"}, \"done\": true}"
        #expect(OllamaLanguageModel.parseStreamLine(payload) == ReplyPiece(text: "hello world", end: .whole, isLast: true))
    }

    @Test("stream line parser extracts the chunked content delta")
    func streamLine() {
        let line = "{\"message\": {\"role\": \"assistant\", \"content\": \"frag\"}, \"done\": false}"
        #expect(OllamaLanguageModel.parseStreamLine(line) == .text("frag"))
    }

    @Test("a blank line says nothing, and a done envelope ends the reply")
    func streamLineSkips() {
        #expect(OllamaLanguageModel.parseStreamLine("") == nil)
        let done = "{\"done\": true, \"total_duration\": 100}"
        #expect(OllamaLanguageModel.parseStreamLine(done) == ReplyPiece(end: .whole, isLast: true))
    }

    @Test("stream line parser surfaces a mid-stream error frame")
    func streamLineError() {
        let line = "{\"error\": \"model runner has unexpectedly stopped\"}"
        #expect(OllamaLanguageModel.parseStreamLine(line) == .streamError("model runner has unexpectedly stopped"))
    }

    @Test("custom endpoint without trailing slash is honored")
    func customEndpoint() throws {
        let model = OllamaLanguageModel(model: "llama3", endpoint: URL(string: "http://10.0.0.5:11434")!)
        let request = try model.buildRequest(prompt: "Hi")
        #expect(request.url?.absoluteString == "http://10.0.0.5:11434/api/chat")
    }
}

private extension OllamaLanguageModel {
    func buildRequest(prompt: String) throws -> URLRequest {
        try buildRequest(history: [ChatTurn(role: .user, text: prompt)])
    }
}
