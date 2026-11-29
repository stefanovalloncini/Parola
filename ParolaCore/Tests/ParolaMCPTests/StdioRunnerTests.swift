import Foundation
import Testing
import ParolaCore
@testable import ParolaMCP

@Suite("StdioRunner")
struct StdioRunnerTests {
    private func recover(_ raw: String) -> JSONRPCID? {
        StdioRunner.recoverRequestID(from: Data(raw.utf8))
    }

    @Test("valid JSON missing 'method' still surfaces the int envelope id")
    func recoversIntID() {
        #expect(recover(#"{"jsonrpc":"2.0","id":99,"foo":"bar"}"#) == .int(99))
    }

    @Test("string ids round-trip through the second pass")
    func recoversStringID() {
        #expect(recover(#"{"jsonrpc":"2.0","id":"abc"}"#) == .string("abc"))
    }

    @Test("truncated/unparseable JSON yields nil — id MUST be null on a parse error")
    func truncatedYieldsNil() {
        #expect(recover(#"{"jsonrpc":"2.0","id":99,"method":"initialize""#) == nil)
        #expect(recover("this is not json at all") == nil)
    }

    @Test("valid JSON with no id field yields nil")
    func noIDYieldsNil() {
        #expect(recover(#"{"jsonrpc":"2.0","method":"x"}"#) == nil)
    }

    private func makePipe() throws -> (read: Int32, write: Int32) {
        var ends: [Int32] = [0, 0]
        try #require(pipe(&ends) == 0)
        return (ends[0], ends[1])
    }

    private func readAvailable(_ descriptor: Int32) -> String {
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = read(descriptor, &bytes, bytes.count)
        return count > 0 ? String(decoding: bytes.prefix(count), as: UTF8.self) : ""
    }

    @Test("after the swap a frame reaches the protocol pipe and anything written to the old descriptor lands on the other pipe")
    func swapKeepsFramesApartFromStrayOutput() throws {
        let protocolPipe = try makePipe()
        let diagnosticsPipe = try makePipe()
        let privateFD = try #require(StdioRunner.divertStdout(protocolPipe.write, to: diagnosticsPipe.write))
        defer { [protocolPipe.read, protocolPipe.write, diagnosticsPipe.read, diagnosticsPipe.write, privateFD].forEach { close($0) } }

        StdioRunner.write(.response(.failure(id: .int(7), code: -32000, message: "frame")), to: privateFD)
        StdioRunner.drainOutput()
        let frame = readAvailable(protocolPipe.read)
        let decoded = try JSONSerialization.jsonObject(with: Data(frame.utf8)) as? [String: Any]
        #expect(frame.hasSuffix("\n"))
        #expect(decoded?["id"] as? Int == 7)

        let stray = "E5RT: shape inference\n"
        #expect(Darwin.write(protocolPipe.write, stray, stray.utf8.count) == stray.utf8.count)
        #expect(readAvailable(diagnosticsPipe.read) == stray)
        #expect(readAvailable(protocolPipe.read).isEmpty)
    }

    @Test("at start the server sweeps the folders its killed runs left, and leaves a fresh one, the app's and the command line's")
    func startSweepsLeftovers() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("parola-mcp-sweep-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        func folder(_ prefix: String, age: TimeInterval) throws -> String {
            let url = temp.appendingPathComponent(prefix + UUID().uuidString)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
            return url.lastPathComponent
        }
        _ = try folder(ConversationScratch.mcpPrefix, age: 3600)
        let fresh = try folder(ConversationScratch.mcpPrefix, age: 10)
        let app = try folder(ConversationScratch.appPrefix, age: 3600)
        let commandLine = try folder(ConversationScratch.commandLinePrefix, age: 3600)

        await StdioRunner.sweepLeftovers(in: temp)
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: temp.path))

        #expect(left == [fresh, app, commandLine])
    }
}
