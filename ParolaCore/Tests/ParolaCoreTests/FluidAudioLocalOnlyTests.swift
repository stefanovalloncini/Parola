import Foundation
import Testing
@testable import ParolaCore

@Suite("FluidAudioLocalOnly")
struct FluidAudioLocalOnlyTests {
    @Test("a Parakeet load with nothing on disk fails at once and fetches nothing")
    func parakeetLoadStaysLocal() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("fluidaudio-local-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ModelStore(modelsDirectory: directory)
        let model = "nvidia_parakeet-tdt-0.6b-v3"

        let refusal = await #expect(throws: (any Error).self) {
            _ = try await ParakeetTranscriber.loadModels(for: model, in: store)
        }
        #expect(String(describing: refusal).localizedCaseInsensitiveContains("offline"), Comment(rawValue: "\(String(describing: refusal))"))
        let installed = store.installedURL(for: model)
        #expect((FileManager.default.subpaths(atPath: installed.path) ?? []).isEmpty)
    }

    @Test("a Parakeet folder missing a file fails as a model to download again, not as a broken engine")
    func missingParakeetFileOffersDownloadAgain() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("fluidaudio-missing-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ModelStore(modelsDirectory: directory)
        let model = "nvidia_parakeet-tdt-0.6b-v3"
        let folder = store.installedURL(for: model)
        for name in ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data("{}".utf8).write(to: folder.appendingPathComponent("parakeet_vocab.json"))

        let thrown = await #expect(throws: ParolaError.self) {
            _ = try await ParakeetTranscriber.loadModels(for: model, in: store)
        }
        let failedModel: String? = if case .modelLoadFailed(let name, _) = thrown { name } else { nil }
        #expect(failedModel == model, Comment(rawValue: String(describing: thrown)))
    }

    @Test("speaker models already on disk are not downloaded again")
    func installedSpeakerModelsStayPut() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("labeler-installed-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ModelStore(modelsDirectory: directory)
        let folder = IncrementalSpeakerLabeler.modelsDirectory(store: store)
        for name in ["pyannote_segmentation.mlmodelc", "wespeaker_v2.mlmodelc"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appendingPathComponent(name).appendingPathComponent("model.mil"))
        }
        let before = FileManager.default.subpaths(atPath: folder.path)?.sorted()

        try await IncrementalSpeakerLabeler.downloadModels(store: store)
        try await IncrementalSpeakerLabeler.downloadModels(store: store)

        #expect(FileManager.default.subpaths(atPath: folder.path)?.sorted() == before)
    }

    @Test("speaker models still being downloaded read as not installed")
    func speakerModelsWaitForTheDownload() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("labeler-download-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ModelStore(modelsDirectory: directory)
        let folder = IncrementalSpeakerLabeler.modelsDirectory(store: store)
        for name in ["pyannote_segmentation.mlmodelc", "wespeaker_v2.mlmodelc"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let sidecar = folder.appendingPathComponent(HuggingFaceDownloader.sidecarFilename)
        try Data("{}".utf8).write(to: sidecar)
        #expect(!IncrementalSpeakerLabeler.modelsInstalled(store: store))

        try FileManager.default.removeItem(at: sidecar)
        #expect(IncrementalSpeakerLabeler.modelsInstalled(store: store))
    }
}
