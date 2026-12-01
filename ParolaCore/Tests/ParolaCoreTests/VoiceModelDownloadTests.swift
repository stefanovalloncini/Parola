import FluidAudio
import Foundation
import Testing
import ParolaTestSupport
@testable import ParolaCore

@Suite("Voice model download")
struct VoiceModelDownloadTests {
    private func makeStore(freeBytes: Int64 = 500_000_000_000, downloadsDisabled: Bool = false) throws -> ModelStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-voice-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let storage = temporaryDefaults("parola-voice-model-")
        storage.set(["disableModelDownloads": downloadsDisabled], forKey: "com.apple.configuration.managed")
        return ModelStore(
            modelsDirectory: dir, managedConfiguration: ManagedConfiguration(storage: storage),
            diskSpace: DiskSpace.fixed(freeBytes, volumeName: "Macintosh HD")
        )
    }

    private func seedInstalled(_ store: ModelStore) throws {
        let dir = IncrementalSpeakerLabeler.modelsDirectory(store: store)
        for name in ModelNames.Diarizer.requiredModels {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(name), withIntermediateDirectories: true)
        }
    }

    @Test("the download is refused when model downloads are turned off, before anything is fetched")
    func refusedByPolicy() async throws {
        let store = try makeStore(downloadsDisabled: true)
        await #expect(throws: ParolaError.self) {
            try await SpeakerVoiceSampler.downloadModel(store: store)
        }
        #expect(SpeakerVoiceSampler.modelInstalled(store: store) == false)
    }

    @Test("the download is refused when the disk has no room for it")
    func refusedForRoom() throws {
        let store = try makeStore(freeBytes: 10_000_000)
        var refused = false
        do {
            try store.checkSpeakerLabelerDownload()
        } catch ParolaError.notEnoughDiskSpace {
            refused = true
        }
        #expect(refused)
    }

    @Test("models already on disk pass the checks and report installed without a download")
    func installedPasses() throws {
        let store = try makeStore(freeBytes: 10_000_000, downloadsDisabled: true)
        try seedInstalled(store)
        try store.checkSpeakerLabelerDownload()
        #expect(SpeakerVoiceSampler.modelInstalled(store: store))
    }
}
