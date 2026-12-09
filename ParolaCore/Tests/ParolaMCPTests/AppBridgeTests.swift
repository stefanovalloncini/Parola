import Darwin
import Foundation
import os
import Testing
@testable import ParolaMCP

/// A bridge on 127.0.0.1 that answers each line from `handler`, with its port and token files in a folder of its own.
private final class FakeBridgeServer: Sendable {
    struct Request: Sendable {
        let cmd: String
        let argsJSON: String
        let auth: String

        var args: [String: Any] {
            (try? JSONSerialization.jsonObject(with: Data(argsJSON.utf8))) as? [String: Any] ?? [:]
        }
    }

    enum Reply: Sendable {
        case result(String)
        case failure(code: String, message: String)
    }

    let directory: URL
    let token = UUID().uuidString
    private let handler: @Sendable (Request) -> Reply
    private let received = OSAllocatedUnfairLock<[Request]>(initialState: [])
    /// Closes the socket in its cancel handler, after the last accept, so a server that reuses the number gets no stray accept.
    private let listener: any DispatchSourceRead
    private let closed = DispatchSemaphore(value: 0)

    init(handler: @escaping @Sendable (Request) -> Reply) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("parola-fake-bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.handler = handler
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(socketFD, 8) == 0 else {
            close(socketFD)
            throw CocoaError(.fileWriteUnknown)
        }
        _ = fcntl(socketFD, F_SETFL, fcntl(socketFD, F_GETFL) | O_NONBLOCK)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socketFD, $0, &length) }
        }
        try Data("\(Int(UInt16(bigEndian: addr.sin_port)))".utf8).write(to: directory.appendingPathComponent("bridge.port"))
        try Data(token.utf8).write(to: directory.appendingPathComponent("bridge.token"))
        listener = DispatchSource.makeReadSource(fileDescriptor: socketFD, queue: DispatchQueue(label: "fake-bridge"))
        listener.setEventHandler { [self] in acceptPending(on: socketFD) }
        listener.setCancelHandler { [closed] in
            close(socketFD)
            closed.signal()
        }
        listener.resume()
    }

    var requests: [Request] { received.withLock { $0 } }
    var commands: [String] { requests.map(\.cmd) }

    func client(timeout: TimeInterval = 10) -> BridgeClient {
        BridgeClient(
            portFileURL: directory.appendingPathComponent("bridge.port"),
            tokenFileURL: directory.appendingPathComponent("bridge.token"),
            discoveryFileURL: directory.appendingPathComponent("bridge.json"),
            timeout: timeout
        )
    }

    /// Returns once the socket is closed, so the port refuses connections from here on.
    func stop() {
        listener.cancel()
        closed.wait()
        try? FileManager.default.removeItem(at: directory)
    }

    private func acceptPending(on socketFD: Int32) {
        while true {
            let client = accept(socketFD, nil, nil)
            guard client >= 0 else { return }
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            var noSigpipe: Int32 = 1
            _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global().async { self.serve(client) }
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var line = Data()
        var byte: UInt8 = 0
        while recv(client, &byte, 1, 0) == 1 {
            if byte == 0x0A { break }
            line.append(byte)
        }
        guard let envelope = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        let args = (try? JSONSerialization.data(withJSONObject: envelope["args"] ?? [String: Any]())) ?? Data("{}".utf8)
        let request = Request(
            cmd: envelope["cmd"] as? String ?? "", argsJSON: String(decoding: args, as: UTF8.self), auth: envelope["auth"] as? String ?? ""
        )
        received.withLock { $0.append(request) }
        let id = envelope["id"] as? String ?? ""
        let reply: String
        switch handler(request) {
        case .result(let json):
            reply = "{\"id\":\"\(id)\",\"ok\":true,\"serverVersion\":2,\"result\":\(json)}\n"
        case .failure(let code, let message):
            let body: [String: Any] = ["id": id, "ok": false, "serverVersion": 2, "error": ["code": code, "message": message, "details": [String: Any]()]]
            reply = String(decoding: (try? JSONSerialization.data(withJSONObject: body)) ?? Data(), as: UTF8.self) + "\n"
        }
        let bytes = Array(reply.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            var sent = 0
            while sent < buffer.count {
                let n = send(client, base + sent, buffer.count - sent, 0)
                guard n > 0 else { return }
                sent += n
            }
        }
    }
}

private final class Notes: Sendable {
    private let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
    func add(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }
}

@Suite("parola app's bridge client")
struct AppBridgeTests {
    private static let handshakeWithChoices = #"{"commands":["_handshake","getBatchJobs","ping","startBatch","waitForAutomationConsent"],"appVersion":"1.1.0","serverVersion":2}"#
    private static let handshakeWithoutChoices = #"{"commands":["_handshake","getBatchJobs","ping","startBatch"],"appVersion":"1.0.0","serverVersion":2}"#
    private static let started = #"{"started":true,"count":1}"#

    private static func consent(_ answer: String) -> FakeBridgeServer.Reply {
        .result("{\"answer\":\"\(answer)\",\"asking\":\(answer == "timedOut")}")
    }

    @Test("a reply comes back parsed and as the bridge client prints it, sent with the token and the arguments")
    func reply() async throws {
        let server = try FakeBridgeServer { request in
            request.cmd == "listEntries" ? .result(#"[{"id":"A","title":"Standup"}]"#) : .result(#"{"pong":true}"#)
        }
        defer { server.stop() }
        let bridge = AppBridge(bridge: server.client())

        let pong = try await bridge.call("ping") as? [String: Any]
        let text = try await bridge.callText("listEntries", argsJSON: Data(#"{"limit":1}"#.utf8))

        #expect(pong?["pong"] as? Bool == true)
        #expect(text.contains("\"title\" : \"Standup\""))
        #expect(server.requests.map(\.auth) == [server.token, server.token])
        #expect(server.requests.last?.args["limit"] as? Int == 1)
    }

    @Test("a refusal carries the app's code and message")
    func refusal() async throws {
        let server = try FakeBridgeServer { _ in .failure(code: "PERMISSION", message: "The user didn't allow automation to record or use files.") }
        defer { server.stop() }

        do {
            _ = try await AppBridge(bridge: server.client()).call("startBatch", ["paths": ["/a.wav"]])
            Issue.record("the call went through")
        } catch let failure as BridgeClient.BridgeFailure {
            #expect(failure.code == "PERMISSION")
            #expect(failure.message == "[PERMISSION] The user didn't allow automation to record or use files.")
        }
    }

    @Test("no port file, or a port nobody listens on, is a bridge that isn't running")
    func notRunning() async throws {
        let server = try FakeBridgeServer { _ in .result("{}") }
        let client = server.client(timeout: 2)
        server.stop()

        await #expect(throws: BridgeClient.BridgeNotRunning.self) { _ = try await AppBridge(bridge: client).call("ping") }

        let closed = try FakeBridgeServer { _ in .result("{}") }
        let port = try String(contentsOf: closed.directory.appendingPathComponent("bridge.port"), encoding: .utf8)
        let stale = try FakeBridgeServer { _ in .result("{}") }
        defer { stale.stop() }
        closed.stop()
        try Data(port.utf8).write(to: stale.directory.appendingPathComponent("bridge.port"))
        await #expect(throws: BridgeClient.BridgeNotRunning.self) { _ = try await AppBridge(bridge: stale.client(timeout: 2)).call("ping") }
    }

    @Test("with a consent wait, the files go once the answer is Allow, and the wait asks for the time given")
    func consentAllowed() async throws {
        let server = try FakeBridgeServer { request in
            if request.cmd == AppBridge.consentCommand {
                Thread.sleep(forTimeInterval: 0.05)
                return Self.consent("allowed")
            }
            return .result(Self.started)
        }
        defer { server.stop() }

        _ = try await AppBridge(bridge: server.client()).startBatch(paths: ["/a.wav"], consentWait: .seconds(90))

        #expect(server.commands == [AppBridge.consentCommand, "startBatch"])
        #expect(server.requests.first?.args["timeoutMs"] as? Int == 90_000)
        #expect(server.requests.last?.args["paths"] as? [String] == ["/a.wav"])
    }

    @Test("a question that stays up is said once; a quick answer says nothing")
    func questionUpIsSaid() async throws {
        for (delay, expected) in [(Duration.milliseconds(1), [AppBridge.questionUpNote]), (.seconds(30), [])] {
            let server = try FakeBridgeServer { request in
                if request.cmd == AppBridge.consentCommand {
                    Thread.sleep(forTimeInterval: 0.2)
                    return Self.consent("allowed")
                }
                return .result(Self.started)
            }
            defer { server.stop() }
            let notes = Notes()

            _ = try await AppBridge(bridge: server.client(), retryPause: .milliseconds(1), questionNoteDelay: delay)
                .startBatch(paths: ["/a.wav"], consentWait: .seconds(10)) { notes.add($0) }

            #expect(notes.all == expected)
        }
    }

    @Test("Don't Allow and no answer in time each queue nothing and say why")
    func consentRefused() async throws {
        for answer in [AppBridge.ConsentAnswer.denied, .timedOut] {
            let server = try FakeBridgeServer { request in
                request.cmd == AppBridge.consentCommand ? Self.consent(answer.rawValue) : .result(Self.started)
            }
            defer { server.stop() }

            await #expect(throws: AppBridge.ConsentNotGiven(answer: answer)) {
                _ = try await AppBridge(bridge: server.client()).startBatch(paths: ["/a.wav"], consentWait: .seconds(10))
            }
            #expect(server.commands == [AppBridge.consentCommand])
        }
    }

    @Test("a wait past the app's limit asks for the limit")
    func consentWaitIsCapped() async throws {
        let server = try FakeBridgeServer { _ in Self.consent("allowed") }
        defer { server.stop() }

        _ = try await AppBridge(bridge: server.client()).waitForConsent(within: .seconds(3600))

        #expect(server.requests.first?.args["timeoutMs"] as? Int == 600_000)
    }

    @Test("an app without the consent command gets the files again each time its own wait runs out, with one note")
    func consentFallback() async throws {
        let startBatches = OSAllocatedUnfairLock(initialState: 0)
        let server = try FakeBridgeServer { request in
            switch request.cmd {
            case AppBridge.consentCommand:
                return .failure(code: "UNKNOWN_COMMAND", message: "Unknown command: \(request.cmd)")
            default:
                let count = startBatches.withLock { count -> Int in
                    count += 1
                    return count
                }
                return count < 3 ? .failure(code: "TIMEOUT", message: "Parola is asking the user to allow automation to record or use files. Try again once they answer.") : .result(Self.started)
            }
        }
        defer { server.stop() }
        let notes = Notes()

        _ = try await AppBridge(bridge: server.client(), retryPause: .milliseconds(1))
            .startBatch(paths: ["/a.wav"], consentWait: .seconds(10)) { notes.add($0) }

        #expect(server.commands == [AppBridge.consentCommand, "startBatch", "startBatch", "startBatch"])
        #expect(notes.all == [AppBridge.askingAgainNote])
    }

    @Test("the per-file choices go only to an app that takes them; an older one gets the paths and a note")
    func choicesFallback() async throws {
        let choices = AppBridge.BatchChoices(language: "en", model: "openai_whisper-large-v3_turbo", exportFormats: ["srt", "txt"], exportDir: "/Out")
        for (handshake, takesChoices) in [(Self.handshakeWithChoices, true), (Self.handshakeWithoutChoices, false)] {
            let server = try FakeBridgeServer { request in
                request.cmd == "_handshake" ? .result(handshake) : .result(Self.started)
            }
            defer { server.stop() }
            let notes = Notes()

            _ = try await AppBridge(bridge: server.client()).startBatch(paths: ["/a.wav"], choices: choices) { notes.add($0) }

            let request = server.requests.last { $0.cmd == "startBatch" }
            let sent = try #require(request).args
            #expect(server.commands == ["_handshake", "startBatch"])
            #expect(sent["paths"] as? [String] == ["/a.wav"])
            #expect((sent["language"] as? String) == (takesChoices ? "en" : nil))
            #expect((sent["model"] as? String) == (takesChoices ? "openai_whisper-large-v3_turbo" : nil))
            #expect((sent["exportFormats"] as? [String]) == (takesChoices ? ["srt", "txt"] : nil))
            #expect((sent["exportDir"] as? String) == (takesChoices ? "/Out" : nil))
            #expect(notes.all == (takesChoices ? [] : [AppBridge.choicesDroppedNote]))
        }
    }

    @Test("a call without choices doesn't ask what the app takes")
    func noChoicesNoHandshake() async throws {
        let server = try FakeBridgeServer { _ in .result(Self.started) }
        defer { server.stop() }

        _ = try await AppBridge(bridge: server.client()).startBatch(paths: ["/a.wav"])

        #expect(server.commands == ["startBatch"])
    }

    @Test("--list summaries: the app's own when it reports them, else the first sentence of the MCP tool for the command")
    func summaries() async throws {
        let server = try FakeBridgeServer { _ in
            .result(#"{"commands":["startBatch","ping","exportAudio"],"summaries":{"ping":"Liveness check."}}"#)
        }
        defer { server.stop() }

        let handshake = try await AppBridge(bridge: server.client()).handshake()

        #expect(handshake.commands == ["exportAudio", "ping", "startBatch"])
        #expect(handshake.summary(of: "ping") == "Liveness check.")
        #expect(handshake.summary(of: "startBatch") == "Submit multiple files for batch transcription.")
        #expect(handshake.summary(of: "exportAudio") == nil)
        #expect(!handshake.takesBatchChoices)
    }
}
