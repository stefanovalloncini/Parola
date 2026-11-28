import Foundation
import Testing
@testable import ParolaCore

@Suite("Earlier model copies after a load")
struct TranscriptionSessionEarlierCopiesTests {
    private actor LoadStub: Transcriber {
        static let engineID = EngineID.whisperKit
        static let capabilities = EngineCapabilities.whisperKitDefaults

        private let fails: Bool
        private var loaded: String?

        init(fails: Bool) { self.fails = fails }

        func load(model: String) async throws {
            if fails { throw ParolaError.engineLoadFailed("stub") }
            loaded = model
        }

        func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
            throw ParolaError.transcriptionFailed("stub")
        }

        func unload() { loaded = nil }
        func loadedModelName() -> String? { loaded }
    }

    private func session(over store: ModelStore, loadFails: Bool) async -> TranscriptionSession {
        let registry = EngineRegistry()
        await registry.register(
            engineID: .whisperKit,
            capabilities: .whisperKitDefaults,
            factory: { _ in LoadStub(fails: loadFails) }
        )
        return TranscriptionSession(modelStore: store, registry: registry, observesMemoryPressure: false)
    }

    private func seed(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("w".utf8).write(to: folder.appendingPathComponent("TextDecoder.mlmodelc"))
    }

    @Test("a model that loads clears the copy it replaced; one that fails to load clears nothing")
    func earlierCopyGoesOnceTheReplacementLoads() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-earlier-copies-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ModelStore(modelsDirectory: root)
        let turbo = "openai_whisper-large-v3_turbo"
        let live = store.installedURL(for: turbo)
        let earlier = root.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(turbo)", isDirectory: true)
        try seed(live)
        try seed(earlier)

        let failing = await session(over: store, loadFails: true)
        await failing.prewarm(modelName: turbo)
        await failing.finishEarlierCopiesCleanup()
        #expect(FileManager.default.fileExists(atPath: earlier.path), "a load that fails deletes nothing")
        #expect(FileManager.default.fileExists(atPath: live.path))

        let working = await session(over: store, loadFails: false)
        await working.prewarm(modelName: turbo)
        await working.finishEarlierCopiesCleanup()
        #expect(!FileManager.default.fileExists(atPath: earlier.path), "the earlier copy goes once the replacement loads")
        #expect(FileManager.default.fileExists(atPath: live.path), "the live install stays")
        await working.unloadModel()
    }
}
