import Foundation
import Network
import Testing
@testable import ParolaCore

@Suite("OpenAI-compatible server over a real socket", .tags(.networking), .timeLimit(.minutes(1)))
struct CloudLanguageModelLoopbackTests {
    @Test("A custom endpoint streams each delta as the server sends it, with the key as a bearer token, and [DONE] ends it on an open connection")
    func streamsAsItArrives() async throws {
        let (firstSeen, sawFirst) = AsyncStream<Void>.makeStream()
        let server = try await LoopbackHTTPServer { request, reply in
            try await reply.start(status: 200, contentType: "text/event-stream")
            try await reply.chunk(#"data: {"choices":[{"delta":{"content":"Hello"}}]}"# + "\n\n")
            for await _ in firstSeen { break }
            try await reply.chunk(#"data: {"choices":[{"delta":{"content":" world"}}]}"# + "\n\n")
            try await reply.chunk("data: [DONE]\n\n")
            await reply.waitForPeerClose()
        }
        let model = CloudLanguageModel(
            openAICompatibleBaseURL: server.baseURL.appending(path: "v1"),
            model: "local-test",
            apiKey: "t55-made-up-key"
        )

        var deltas: [String] = []
        for try await delta in model.stream(history: [ChatTurn(role: .user, text: "Say hello")]) {
            deltas.append(delta)
            if deltas.count == 1 { sawFirst.yield() }
        }

        #expect(deltas == ["Hello", " world"])
        let request = try #require(await server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/v1/chat/completions")
        #expect(request.headers["authorization"] == "Bearer t55-made-up-key")
        let body = try JSONSerialization.jsonObject(with: request.body) as? [String: Any]
        #expect(body?["model"] as? String == "local-test")
        #expect(body?["stream"] as? Bool == true)
    }

    @Test("A reply is waited for longer before its first words than after them, when pings alone don't keep it going")
    func silenceEndsAReply() async throws {
        let server = try await LoopbackHTTPServer { _, reply in
            try await reply.start(status: 200, contentType: "text/event-stream")
            try await Task.sleep(for: .milliseconds(300))
            try await reply.chunk(#"data: {"choices":[{"delta":{"content":"Hello"}}]}"# + "\n\n")
            while true {
                try await reply.chunk(": ping\n\n")
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        let model = CloudLanguageModel(
            openAICompatibleBaseURL: server.baseURL.appending(path: "v1"), model: "local-test", apiKey: nil,
            silence: ReplyReader.Silence(beforeText: .seconds(50), afterText: .milliseconds(100))
        )

        let asked = ContinuousClock.now
        var deltas: [String] = []
        let error = await #expect(throws: CloudLLMError.self) {
            for try await delta in model.stream(history: [ChatTurn(role: .user, text: "Hi")]) { deltas.append(delta) }
        }
        #expect(deltas == ["Hello"])
        #expect(asked.duration(to: .now) < .seconds(25), "the shorter limit counts from the last words")
        guard case .streamError? = error else {
            Issue.record("the server was there, so it is the reply that stopped; got \(String(describing: error))")
            return
        }
    }

    @Test("A refused key ends the stream with the server's HTTP status")
    func refusedKeySurfacesStatus() async throws {
        let server = try await LoopbackHTTPServer { _, reply in
            try await reply.start(status: 401, contentType: "application/json")
            try await reply.chunk(#"{"error":{"message":"Incorrect API key provided","code":"invalid_api_key"}}"#)
            try await reply.end()
        }
        let model = CloudLanguageModel(
            openAICompatibleBaseURL: server.baseURL.appending(path: "v1"),
            model: "local-test",
            apiKey: "t55-wrong-key"
        )

        let error = await #expect(throws: CloudLLMError.self) {
            for try await _ in model.stream(history: [ChatTurn(role: .user, text: "Hi")]) {}
        }
        guard case .requestFailed(_, let status, let body)? = error else {
            Issue.record("expected requestFailed, got \(String(describing: error))")
            return
        }
        #expect(status == 401)
        #expect(body.contains("invalid_api_key"))
    }

    @Test("Stopping a reply closes the connection, so the server stops generating")
    func stoppingClosesTheConnection() async throws {
        let (closed, sawClose) = AsyncStream<Void>.makeStream()
        let server = try await LoopbackHTTPServer { _, reply in
            try await reply.start(status: 200, contentType: "text/event-stream")
            try await reply.chunk(#"data: {"choices":[{"delta":{"content":"Once"}}]}"# + "\n\n")
            await reply.waitForPeerClose()
            sawClose.yield()
        }
        let model = CloudLanguageModel(
            openAICompatibleBaseURL: server.baseURL.appending(path: "v1"),
            model: "local-test",
            apiKey: nil
        )

        let consumer = Task {
            for try await _ in model.stream(history: [ChatTurn(role: .user, text: "Tell me a story")]) {
                return
            }
        }
        try await consumer.value
        for await _ in closed { break }
        #expect(await server.requests.count == 1)
    }

    @Test("Audio counts as not received only when the connection failed before all of it was sent")
    func uploadNotReceived() async throws {
        let dropping = try await LoopbackHTTPServer { _, reply in reply.connection.forceCancel() }
        let transport = URLSessionCloudTransport()
        func upload(to base: URL) -> URLRequest {
            var request = URLRequest(url: base.appending(path: "v1/audio/transcriptions"))
            request.httpMethod = "POST"
            return request
        }

        let lost = await #expect(throws: URLError.self) { try await transport.send(upload(to: dropping.baseURL), body: Data(count: 300_000)) }
        #expect(lost?.code == .networkConnectionLost)
        let dead = URL(string: "http://127.0.0.1:\(try closedLoopbackPort())")!
        await #expect(throws: CloudRequestNotReceived.self) { try await transport.send(upload(to: dead), body: Data(count: 300_000)) }
    }

    private func redirectingAndTarget() async throws -> (redirecting: LoopbackHTTPServer, target: LoopbackHTTPServer) {
        let target = try await LoopbackHTTPServer { _, reply in
            try await reply.start(status: 200, contentType: "application/json")
            try await reply.chunk(#"{"choices":[{"message":{"content":"sent on"}}],"message":{"content":"sent on"}}"#)
            try await reply.end()
        }
        let port = try #require(target.baseURL.port)
        let redirecting = try await LoopbackHTTPServer { _, reply in
            try await reply.start(status: 307, contentType: "text/plain", headers: ["Location": "http://localhost:\(port)/v1/chat/completions"])
            try await reply.end()
        }
        return (redirecting, target)
    }

    @Test("A custom endpoint that redirects to another host is not followed, with a transcript or without")
    func customEndpointRefusesAnotherHost() async throws {
        let (redirecting, target) = try await redirectingAndTarget()
        let model = CloudLanguageModel(openAICompatibleBaseURL: redirecting.baseURL.appending(path: "v1"), model: "local-test", apiKey: "t87-made-up-key")
        let history = [ChatTurn(role: .user, text: "Hi")]

        let answered = await #expect(throws: CloudLLMError.self) { try await model.respond(history: history) }
        let streamed = await #expect(throws: CloudLLMError.self) { for try await _ in model.stream(history: history) {} }

        for error in [answered, streamed] {
            guard case .requestFailed(_, let status, _)? = error else {
                Issue.record("expected requestFailed, got \(String(describing: error))")
                continue
            }
            #expect(status == 307)
        }
        #expect(await redirecting.requests.count == 2)
        #expect(await target.requests.isEmpty)
    }

    @Test("Ollama redirecting to another host is not followed, with a transcript or without")
    func ollamaRefusesAnotherHost() async throws {
        let (redirecting, target) = try await redirectingAndTarget()
        let model = OllamaLanguageModel(model: "llama3.2:3b", endpoint: redirecting.baseURL)
        let history = [ChatTurn(role: .user, text: "Hi")]

        let answered = await #expect(throws: OllamaError.self) { try await model.respond(history: history) }
        let streamed = await #expect(throws: OllamaError.self) { for try await _ in model.stream(history: history) {} }

        for error in [answered, streamed] {
            guard case .requestFailed(let status, _)? = error else {
                Issue.record("expected requestFailed, got \(String(describing: error))")
                continue
            }
            #expect(status == 307)
        }
        #expect(await redirecting.requests.count == 2)
        #expect(await target.requests.isEmpty)
    }

    @Test("A server that isn't running is named by the address it was asked at")
    func deadServerIsNamed() async throws {
        let port = try closedLoopbackPort()
        let base = URL(string: "http://127.0.0.1:\(port)")!
        let hello = [ChatTurn(role: .user, text: "Hi")]

        let ollama = OllamaLanguageModel(model: "llama3.2:3b", endpoint: base)
        let ollamaError = await #expect(throws: OllamaError.self) { try await ollama.respond(history: hello) }
        #expect(ollamaError?.localizedDescription == "Ollama isn't answering at 127.0.0.1:\(port).")

        let custom = CloudLanguageModel(openAICompatibleBaseURL: base.appending(path: "v1"), model: "local-test", apiKey: nil)
        let customError = await #expect(throws: CloudLLMError.self) {
            for try await _ in custom.stream(history: hello) {}
        }
        #expect(customError?.localizedDescription == "The server isn't answering at 127.0.0.1:\(port).")
    }
}

/// A loopback port nothing listens on: the system hands it out free, and the test's socket lets it go at once.
private func closedLoopbackPort() throws -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
        }
    }
    guard fd >= 0, bound else { throw POSIXError(.EADDRNOTAVAIL) }
    return UInt16(bigEndian: address.sin_port)
}

/// An HTTP/1.1 server on 127.0.0.1 for tests that need a real socket. Each request goes to `respond`,
/// which writes a chunked reply.
private final class LoopbackHTTPServer: Sendable {
    struct Request: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    struct Reply: Sendable {
        let connection: NWConnection

        func start(status: Int, contentType: String, headers: [String: String] = [:]) async throws {
            let extra = headers.map { "\($0.key): \($0.value)\r\n" }.joined()
            try await send("HTTP/1.1 \(status) Test\r\nContent-Type: \(contentType)\r\n\(extra)Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n")
        }

        func chunk(_ text: String) async throws {
            let data = Data(text.utf8)
            try await send(String(data.count, radix: 16) + "\r\n" + text + "\r\n")
        }

        func end() async throws {
            try await send("0\r\n\r\n")
            connection.cancel()
        }

        func waitForPeerClose() async {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                Self.drain(connection) { done.resume() }
            }
        }

        private static func drain(_ connection: NWConnection, then done: @escaping @Sendable () -> Void) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, isComplete, error in
                if isComplete || error != nil {
                    connection.cancel()
                    done()
                } else {
                    drain(connection, then: done)
                }
            }
        }

        private func send(_ text: String) async throws {
            try await withCheckedThrowingContinuation { (sent: CheckedContinuation<Void, any Error>) in
                connection.send(content: Data(text.utf8), completion: .contentProcessed { error in
                    if let error { sent.resume(throwing: error) } else { sent.resume() }
                })
            }
        }
    }

    private actor Log {
        var requests: [Request] = []
        func append(_ request: Request) { requests.append(request) }
    }

    let baseURL: URL
    private let listener: NWListener
    private let log: Log

    var requests: [Request] {
        get async { await log.requests }
    }

    init(respond: @escaping @Sendable (Request, Reply) async throws -> Void) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "LoopbackHTTPServer")
        let log = Log()
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Self.readRequest(connection, buffer: Data()) { request in
                Task {
                    await log.append(request)
                    try? await respond(request, Reply(connection: connection))
                }
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { ready in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    ready.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    ready.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        self.listener = listener
        self.log = log
        self.baseURL = URL(string: "http://127.0.0.1:\(port)")!
    }

    deinit {
        listener.cancel()
    }

    private static func readRequest(
        _ connection: NWConnection,
        buffer: Data,
        then handle: @escaping @Sendable (Request) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = parse(buffer) {
                handle(request)
            } else if !isComplete, error == nil {
                readRequest(connection, buffer: buffer, then: handle)
            } else {
                connection.cancel()
            }
        }
    }

    private static func parse(_ buffer: Data) -> Request? {
        guard let split = buffer.firstRange(of: Data("\r\n\r\n".utf8)),
              let head = String(data: buffer[..<split.lowerBound], encoding: .utf8)
        else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ")
        guard start.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = buffer[split.upperBound...]
        guard body.count >= Int(headers["content-length"] ?? "0") ?? 0 else { return nil }
        return Request(method: String(start[0]), path: String(start[1]), headers: headers, body: Data(body))
    }
}
