import Foundation
import Testing
import ParolaCore
@testable import ParolaMCP

private struct UnusedBridge: BridgeProtocol {
    func call(_ cmd: String, argsJSON: Data) async throws -> String { "{}" }
}

@Suite("Keep transcripts in the Library")
struct KeepTranscriptsTests {
    /// How many entries the library holds after each call.
    private func entries(after calls: [[String: Any]], keeps: Bool) async throws -> [Int] {
        let root = FileManager.default.temporaryDirectory.appending(path: "parola-mcp-keep-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = root.appending(path: "talk.wav")
        try Data("RIFFmcpkeep".utf8).write(to: audio)
        let registry = EngineRegistry()
        let response = MockTranscriberResponse(
            segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "We meet on Friday.")], language: "en", modelName: "openai_whisper-tiny"
        )
        await registry.register(engineID: .whisperKit, capabilities: .whisperKitDefaults) { _ in
            MockTranscriber.make(response: response, clock: ContinuousClock())
        }
        let modelStore = ModelStore(modelsDirectory: root)
        let installed = modelStore.installedURL(for: "openai_whisper-tiny")
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        try Data("weights".utf8).write(to: installed.appending(path: "model.bin"))
        let library = LibraryStore(libraryURL: root.appending(path: "Library"), extraIndexer: nil)
        let server = MCPServer(
            session: TranscriptionSession(modelStore: modelStore, registry: registry), modelStore: modelStore, libraryStore: library,
            bridge: UnusedBridge(), keepsTranscripts: { keeps }
        )
        var counts: [Int] = []
        for (index, call) in calls.enumerated() {
            let arguments = call.merging(["path": audio.path, "model": "openai_whisper-tiny"]) { first, _ in first }
            _ = try await server.handle(JSONRPCRequest(
                jsonrpc: "2.0", id: .int(index), method: "tools/call",
                params: AnyDecodable(["name": "parola_transcribe", "arguments": arguments] as [String: Any])
            ))
            counts.append(await library.list().count)
        }
        return counts
    }

    @Test("with the setting on, a transcript is kept once; a call that says otherwise is followed")
    func settingOn() async throws {
        let counts = try await entries(after: [["save": false], [:], [:], ["save": true]], keeps: true)
        #expect(counts == [0, 1, 1, 2])
    }

    @Test("with the setting off, only a call that asks is kept")
    func settingOff() async throws {
        let counts = try await entries(after: [[:], ["save": true]], keeps: false)
        #expect(counts == [0, 1])
    }
}
