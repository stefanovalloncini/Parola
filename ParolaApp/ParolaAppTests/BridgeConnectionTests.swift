import Darwin
import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Bridge connections", .serialized)
struct BridgeConnectionTests {

    /// A loopback socket the test reads without blocking, since the server it talks to runs on the same main actor.
    @MainActor
    private final class Client {
        private let descriptor: Int32
        private var received = Data()

        init(port: UInt16) throws {
            descriptor = socket(AF_INET, SOCK_STREAM, 0)
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard connected == 0 else {
                close(descriptor)
                throw AutomationError.internal("could not connect to the bridge on port \(port)")
            }
            _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        }

        func send(_ line: String) {
            let bytes = Array((line + "\n").utf8)
            _ = Darwin.send(descriptor, bytes, bytes.count, 0)
        }

        func result() async -> [String: AutomationValue]? {
            let arrived = await waitUntil(timeoutMs: 10_000) { [self] in
                var chunk = [UInt8](repeating: 0, count: 4_096)
                while true {
                    let count = recv(descriptor, &chunk, chunk.count, 0)
                    guard count > 0 else { break }
                    received.append(contentsOf: chunk.prefix(count))
                }
                return received.contains(0x0A)
            }
            guard arrived, let newline = received.firstIndex(of: 0x0A) else { return nil }
            let line = received.prefix(upTo: newline)
            received.removeSubrange(...newline)
            guard let object = try? JSONSerialization.jsonObject(with: line),
                  case .object(let reply) = AutomationValue(object),
                  case .object(let result)? = reply["result"] else { return nil }
            return result
        }

        func hangUp() {
            close(descriptor)
        }
    }

    @MainActor
    private struct Rig {
        let model: AppModel
        let server: ParolaAutomationServer
        let directory: URL
        let port: UInt16
        let token: String

        func request(_ cmd: String, _ args: String = "{}") -> String {
            #"{"id":"\#(cmd)","cmd":"\#(cmd)","auth":"\#(token)","args":\#(args)}"#
        }

        func stop() {
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func startServer() async throws -> Rig {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-bridge-connection-\(UUID().uuidString)", isDirectory: true)
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("connections"))
        let server = try ParolaAutomationServer(model: model, cacheDirectory: directory)
        var listening: UInt16?
        server.start { listening = $0 }
        guard await waitUntil(timeoutMs: 10_000, { listening != nil }), let port = listening else {
            server.stop()
            throw AutomationError.internal("the bridge did not start listening")
        }
        let token = try String(contentsOf: directory.appendingPathComponent("bridge.token"), encoding: .utf8)
        return Rig(model: model, server: server, directory: directory, port: port, token: token)
    }

    @Test("the bridge listens on this Mac's loopback interface alone")
    func listensOnLoopbackOnly() {
        #expect(ParolaAutomationServer.listenerParameters().requiredInterfaceType == .loopback)
    }

    @Test("a wait ends when its client closes the connection")
    func waitEndsWithItsClient() async throws {
        let rig = try await startServer()
        defer { rig.stop() }
        let client = try Client(port: rig.port)

        client.send(rig.request("waitForRevision", #"{"min":999999,"timeoutMs":600000}"#))
        #expect(await waitUntil(timeoutMs: 10_000) { rig.server.runningCommandCount == 1 })

        client.hangUp()

        #expect(await waitUntil(timeoutMs: 10_000) { rig.server.runningCommandCount == 0 })
        withExtendedLifetime(rig.model) {}
    }

    @Test("a connection that ran a wait still answers: the next request, and one that arrived while the wait ran")
    func requestsAfterAndDuringAWait() async throws {
        let rig = try await startServer()
        defer { rig.stop() }
        let client = try Client(port: rig.port)

        client.send(rig.request("waitForPhase", #"{"phase":"idle","timeoutMs":5000}"#))
        #expect(await client.result()?["matched"] == .bool(true))
        client.send(rig.request("ping"))
        #expect(await client.result()?["pong"] == .bool(true))

        client.send(rig.request("waitForRevision", #"{"min":999999,"timeoutMs":300}"#))
        #expect(await waitUntil(timeoutMs: 10_000) { rig.server.runningCommandCount == 1 })
        client.send(rig.request("ping"))
        #expect(await client.result()?["timedOut"] == .bool(true))
        #expect(await client.result()?["pong"] == .bool(true))
        client.hangUp()
        withExtendedLifetime(rig.model) {}
    }

    @Test("a poll ends at once when its task is cancelled, without running out its time")
    func pollEndsOnCancellation() async {
        let clock = TestClock()
        let poll = Task { @MainActor in
            await pollUntilHolds(on: clock, timeoutMs: 600_000) { false }
        }
        #expect(await waitUntil { clock.sleeperCount == 1 })

        poll.cancel()

        #expect(await poll.value == false)
    }
}
