import Foundation
import Testing
import ParolaCore
@testable import ParolaMCP

@Suite("MCP tools that change an entry or a word")
struct MCPLibraryEditTests {
    /// The app's refusal of an id it doesn't know, whatever the command.
    private struct RefusingApp: BridgeProtocol {
        func call(_ cmd: String, argsJSON: Data) async throws -> String {
            throw BridgeClient.BridgeFailure(message: "[NOT_FOUND] entry not found: nope", code: "NOT_FOUND")
        }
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

    @Test("the server never edits an entry itself, so what the app refuses stays as it was")
    func refusalsChangeNothing() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-mcp-edit-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let app = LibraryStore(libraryURL: url, extraIndexer: nil)
        let transcript = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: "Hello.")], language: "en", modelName: "m")
        let entry = try await app.add(transcript: transcript, audioSource: nil, title: "Planning")
        let manifest = entry.bundleURL.appendingPathComponent("manifest.json")
        let before = try Data(contentsOf: manifest)
        let server = MCPServer(
            libraryStore: LibraryStore(libraryURL: url, extraIndexer: nil, role: .reader), bridge: RefusingApp(), features: .all, words: { [] }
        )

        let edits: [(String, [String: Any])] = [
            ("parola_rename_entry", ["title": "New"]), ("parola_set_entry_labels", ["labels": ["Work"]]),
            ("parola_move_entry", ["folder": ""]), ("parola_add_entry_note", ["text": "A note"]),
        ]
        for (tool, args) in edits {
            let reply = try await call(server, tool, args.merging(["id": entry.id]) { _, id in id })
            #expect(reply.isError && reply.text.contains("NOT_FOUND"), "\(tool)")
        }
        #expect(try Data(contentsOf: manifest) == before)
    }

    @Test("parola_list_words gives the id parola_remove_word takes")
    func listsWordsWithTheirIDs() async throws {
        let rule = FindReplaceRule(find: "post gress", replace: "Postgres", appliesTo: .dictation)
        let server = MCPServer(libraryStore: scratchLibraryStore(), bridge: RefusingApp(), features: .all, words: { [rule] })
        let listed = try await call(server, "parola_list_words", [:])
        #expect(try JSONDecoder().decode([WordRow].self, from: Data(listed.text.utf8)) == [WordRow(rule)])
    }
}
