import Foundation
import Testing
@testable import ParolaCore

@Suite("Cohere Transcribe and Parakeet Ultra on disk")
struct CohereUltraStoreTests {
    private static let cohere = "cohere_transcribe-2.0-nano"
    private static let ultra = "moondream_parakeet-ultra"

    private func temporaryStore() throws -> (ModelStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-new-models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (ModelStore(modelsDirectory: directory, managedConfiguration: ManagedConfiguration(plistOverride: [:])), directory)
    }

    /// Lays the pinned files out as a finished download would, a stub file in each folder entry.
    private func installPinnedFiles(of model: String, in store: ModelStore, revision: String? = nil) throws {
        let pin = try #require(ModelCatalog.variant(id: model)?.downloadSource.pin)
        let folder = store.installedURL(for: model)
        for entry in pin.include {
            let url = folder.appendingPathComponent(entry)
            if entry.hasSuffix("/") {
                try FileManager.default.createDirectory(at: url.appendingPathComponent("weights"), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: url.appendingPathComponent("coremldata.bin"))
                try Data("x".utf8).write(to: url.appendingPathComponent("weights/weight.bin"))
            } else {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("{}".utf8).write(to: url)
            }
        }
        try Data((revision ?? pin.revision).utf8).write(to: folder.appendingPathComponent(HuggingFaceDownloader.revisionFilename))
    }

    @Test("Cohere installs into its repo folder and loads from the q8 folder in it; Ultra into the folder FluidAudio reads")
    func installFolders() throws {
        let (store, directory) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let models = directory.appendingPathComponent("models").path

        #expect(store.installedURL(for: Self.cohere).path == models + "/FluidInference/cohere-transcribe-2.0-nano-coreml")
        #expect(CohereTranscriber.filesURL(for: Self.cohere, in: store).path == models + "/FluidInference/cohere-transcribe-2.0-nano-coreml/q8")
        #expect(store.installedURL(for: Self.ultra).path == models + "/FluidInference/parakeet-ultra")
    }

    @Test("a pinned model counts as installed only with its own commit's finished files")
    func pinnedInstallNeedsItsCommit() throws {
        let (store, directory) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        for model in [Self.cohere, Self.ultra] {
            #expect(!store.isInstalled(model), "\(model) before")
            try installPinnedFiles(of: model, in: store, revision: String(repeating: "0", count: 40))
            #expect(!store.isInstalled(model), "\(model) at another commit")
            try installPinnedFiles(of: model, in: store)
            #expect(store.isInstalled(model), "\(model) at its pin")

            let sidecar = store.installedURL(for: model).appendingPathComponent(HuggingFaceDownloader.sidecarFilename)
            try Data("{}".utf8).write(to: sidecar)
            #expect(!store.isInstalled(model), "\(model) while a download runs")
            try FileManager.default.removeItem(at: sidecar)
        }

        let encoderWeights = store.installedURL(for: Self.cohere).appendingPathComponent("q8/cohere_encoder_v3.mlmodelc/weights/weight.bin")
        try FileManager.default.removeItem(at: encoderWeights)
        #expect(!store.isInstalled(Self.cohere), "a bundle with its weights gone")
    }

    @Test("the download asks Hugging Face for the pinned commit only, and fetches exactly the listed q8 files")
    func downloadNamesThePin() async throws {
        let (store, directory) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let entry = try #require(ModelCatalog.variant(id: Self.cohere))
        let pin = try #require(entry.downloadSource.pin)
        let repo = entry.downloadSource.huggingFaceRepo
        let wanted = [
            "q8/alignment_tokenizer.json", "q8/cohere_alignment_head.mlmodelc/coremldata.bin",
            "q8/cohere_decoder_cache_external_v4.mlmodelc/coremldata.bin", "q8/cohere_encoder_v3.mlmodelc/coremldata.bin",
            "q8/cohere_encoder_v3.mlmodelc/weights/weight.bin", "q8/vocab.json",
        ]
        let skipped = ["q8/cohere_encoder.mlmodelc/coremldata.bin", "q8/cohere_decoder_cache_external_v5.mlmodelc/coremldata.bin", "f16/vocab.json"]
        let listing = "[" + (wanted + skipped).map { #"{"type":"file","path":"\#($0)","size":1}"# }.joined(separator: ",") + "]"
        let hub = HubStub { request in
            guard let url = request.url else { return .status(400) }
            return url.path.hasPrefix("/api/models/") ? .ok(listing) : .ok("x")
        }

        let installed = try await store.fetchFiles(of: entry.downloadSource, model: Self.cohere, urlSession: hub.makeSession(), progress: nil)

        let paths = hub.requests.map(\.path)
        #expect(paths.first == "/api/models/\(repo)/tree/\(pin.revision)")
        #expect(Set(paths.dropFirst()) == Set(wanted.map { "/\(repo)/resolve/\(pin.revision)/\($0)" }))
        #expect(installed.standardizedFileURL == store.installedURL(for: Self.cohere).standardizedFileURL)
        #expect(HuggingFaceDownloader.installedRevision(at: installed) == pin.revision)
    }

    @Test("Cohere with nothing on disk fails as a model to download again and fetches nothing")
    func cohereLoadStaysLocal() async throws {
        let (store, directory) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let thrown = await #expect(throws: ParolaError.self) {
            try await CohereTranscriber(modelStore: store).load(model: Self.cohere)
        }
        let failedModel: String? = if case .modelLoadFailed(let name, _) = thrown { name } else { nil }
        #expect(failedModel == Self.cohere, Comment(rawValue: String(describing: thrown)))
        #expect((FileManager.default.subpaths(atPath: store.installedURL(for: Self.cohere).path) ?? []).isEmpty)
    }

    @Test("Ultra with nothing on disk fails at once offline and fetches nothing")
    func ultraLoadStaysLocal() async throws {
        let (store, directory) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let refusal = await #expect(throws: (any Error).self) {
            _ = try await ParakeetTranscriber.loadModels(for: Self.ultra, in: store)
        }
        #expect(String(describing: refusal).localizedCaseInsensitiveContains("offline"), Comment(rawValue: String(describing: refusal)))
        #expect((FileManager.default.subpaths(atPath: store.installedURL(for: Self.ultra).path) ?? []).isEmpty)
    }
}
