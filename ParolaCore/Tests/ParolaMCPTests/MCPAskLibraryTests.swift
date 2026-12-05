import Foundation
import Testing
import ParolaCore
@testable import ParolaMCP

@Suite("MCP read entry and ask library")
struct MCPAskLibraryTests {
    private struct CannedModel: LanguageModel {
        let reply: String
        func respond(history: [ChatTurn]) async throws -> String { reply }
    }

    private func makeServer(reply: String) throws -> (URL, LibraryStore, MCPServer) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-mcp-ask-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let server = MCPServer(
            libraryStore: LibraryStore(libraryURL: url, extraIndexer: nil, role: .reader),
            bridge: NullBridge(),
            features: .all,
            questionModel: { _ in CannedModel(reply: reply) }
        )
        return (url, LibraryStore(libraryURL: url, extraIndexer: nil), server)
    }

    private func call(_ server: MCPServer, _ name: String, _ arguments: [String: Any]) async throws -> (text: String, isError: Bool) {
        let request = JSONRPCRequest(
            jsonrpc: "2.0", id: .int(7), method: "tools/call",
            params: AnyDecodable(["name": name, "arguments": arguments] as [String: Any])
        )
        let response = try #require(try await server.handle(request))
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(response)) as? [String: Any])
        let result = try #require(json["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        return (content.compactMap { $0["text"] as? String }.joined(separator: "\n"), result["isError"] as? Bool ?? false)
    }

    @Test("both tools are listed with their required arguments")
    func schemas() throws {
        let tools = Dictionary(uniqueKeysWithValues: ToolRegistry.allTools().map { ($0.name, $0) })
        for (name, required) in [("parola_read_entry", ["id"]), ("parola_ask_library", ["question"])] {
            let tool = try #require(tools[name])
            let schema = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(tool)) as? [String: Any])
            let input = try #require(schema["inputSchema"] as? [String: Any])
            #expect(input["required"] as? [String] == required)
        }
    }

    @Test("read_entry gives the timed lines with speakers; ask_library answers with sources")
    func dispatch() async throws {
        let (url, app, server) = try makeServer(reply: "The budget is ten thousand [1].")
        defer { try? FileManager.default.removeItem(at: url) }
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 5, text: "Welcome.", speaker: "Anna"),
                TranscriptSegment(id: 1, start: 65, end: 70, text: "The budget is ten thousand.", speaker: "Marco"),
            ],
            language: "en", modelName: "openai_whisper-tiny", durationSeconds: 70
        )
        let entry = try await app.add(transcript: transcript, audioSource: nil, title: "Planning")
        await app.flush()

        let read = try await call(server, "parola_read_entry", ["id": entry.id])
        #expect(read.text.hasPrefix("# Planning"))
        #expect(read.text.contains("01:05  Marco: The budget is ten thousand."))

        let asked = try await call(server, "parola_ask_library", ["question": "What is the budget?"])
        #expect(!asked.isError)
        #expect(asked.text.contains("The budget is ten thousand [1]."))
        #expect(asked.text.contains("[1] `\(entry.id)` Planning, at 00:00"))

        let twoScopes = try await call(server, "parola_ask_library", ["question": "budget", "ids": [entry.id], "after": "2026-01-01"])
        #expect(twoScopes.isError)
        let missing = try await call(server, "parola_read_entry", ["id": "nope"])
        #expect(missing.isError)
    }
}

private struct NullBridge: BridgeProtocol {
    func call(_ cmd: String, argsJSON: Data) async throws -> String { "{}" }
}
