import Foundation
import Testing
import ParolaCore
@testable import ParolaMCP

@Suite("MCP timing and library stats")
struct MCPStatsTests {
    private func tempLibrary() throws -> (LibraryStore, URL) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-mcp-stats-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return (LibraryStore(libraryURL: tmp, extraIndexer: nil), tmp)
    }

    private func toolCall(name: String, id: Int) -> JSONRPCRequest {
        JSONRPCRequest(
            jsonrpc: "2.0",
            id: .int(id),
            method: "tools/call",
            params: AnyDecodable(["name": name, "arguments": [String: Any]()] as [String: Any])
        )
    }

    private func encode(_ response: JSONRPCResponse) throws -> [String: Any] {
        let data = try JSONEncoder().encode(response)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func textBlocks(from json: [String: Any]) throws -> [String] {
        let result = try #require(json["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        return content.compactMap { $0["text"] as? String }
    }

    @Test("the transcribe result carries the two keys a caller parses")
    func timingNoteCarriesBothKeys() throws {
        var transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 592, text: "hi")],
            language: "en",
            modelName: "tiny",
            durationSeconds: 592
        )
        transcript.transcriptionSeconds = 37
        let note = try #require(TranscribeReport.timingNote(for: transcript))

        #expect(note.contains("transcription_seconds: 37.00"))
        #expect(note.contains("speed_factor: 16.00"))
        #expect(note.hasPrefix("Transcribed in 37 s"))
    }

    @Test("a transcript that never ran through a file gets no timing block")
    func untimedTranscriptHasNoNote() {
        let transcript = Transcript(segments: [], language: "en", modelName: "tiny")
        #expect(TranscribeReport.timingNote(for: transcript) == nil)
    }

    @Test("parola_library_stats is registered under the engine namespace")
    func toolIsRegistered() {
        #expect(ToolRegistry.allToolNames().contains("parola_library_stats"))
    }

    @Test("parola_library_stats reports the library it is pointed at")
    func statsToolReportsTheLibrary() async throws {
        let (store, tmp) = try tempLibrary()
        defer { try? FileManager.default.removeItem(at: tmp) }
        var transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 600, text: "una prova")],
            language: "it",
            modelName: "openai_whisper-tiny",
            durationSeconds: 600
        )
        transcript.transcriptionSeconds = 37.5
        _ = try await store.add(transcript: transcript, audioSource: nil, title: "Timed")
        let server = MCPServer(libraryStore: store, bridge: NullBridge())

        let response = try #require(try await server.handle(toolCall(name: "parola_library_stats", id: 201)))
        let text = try textBlocks(from: try encode(response)).joined(separator: "\n")

        #expect(text.contains("Transcripts: 1"))
        #expect(text.contains("Timed: 1 of 1"))
        #expect(text.contains("16× real time"))
    }

    @Test("an empty library answers in one line instead of a page of zeroes")
    func statsToolOnAnEmptyLibrary() async throws {
        let (store, tmp) = try tempLibrary()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let server = MCPServer(libraryStore: store, bridge: NullBridge())

        let response = try #require(try await server.handle(toolCall(name: "parola_library_stats", id: 202)))
        let text = try textBlocks(from: try encode(response)).joined()

        #expect(text == "The library is empty.")
    }
}

private struct NullBridge: BridgeProtocol {
    func call(_ cmd: String, argsJSON: Data) async throws -> String { "{}" }
}

@Suite("MCP chapters and flags")
struct MCPChaptersAndFlagsTests {
    private func call(_ server: MCPServer, _ arguments: [String: Any]) async throws -> (text: String, isError: Bool) {
        let request = JSONRPCRequest(
            jsonrpc: "2.0",
            id: .int(301),
            method: "tools/call",
            params: AnyDecodable(["name": "parola_get_chapters_and_flags", "arguments": arguments] as [String: Any])
        )
        let response = try #require(try await server.handle(request))
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(response)) as? [String: Any])
        let result = try #require(json["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        return (content.compactMap { $0["text"] as? String }.joined(), result["isError"] as? Bool ?? false)
    }

    @Test("parola_get_chapters_and_flags returns an entry's chapters and flags as JSON")
    func readsMarks() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-mcp-marks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(libraryURL: folder, extraIndexer: nil)
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 60, text: "una prova")],
            language: "it", modelName: "m", chapters: [Chapter(id: "c1", title: "Apertura", start: 0)]
        )
        let entry = try await store.add(transcript: transcript, audioSource: nil, takeMarkers: [42])
        let server = MCPServer(libraryStore: store, bridge: NullBridge())

        #expect(ToolRegistry.allToolNames().contains("parola_get_chapters_and_flags"))
        let reply = try await call(server, ["id": entry.id])
        let json = try #require(try JSONSerialization.jsonObject(with: Data(reply.text.utf8)) as? [String: Any])
        #expect((json["chapters"] as? [[String: Any]])?.first?["title"] as? String == "Apertura")
        #expect((json["flags"] as? [[String: Any]])?.first?["time"] as? Double == 42)

        let missing = try await call(server, ["id": "nope"])
        #expect(missing.isError)

        try await store.delete(entry.id)
        let deleted = try await call(server, ["id": entry.id])
        #expect(deleted.isError, "a transcript in Recently Deleted answers as one that isn't there")
    }
}
