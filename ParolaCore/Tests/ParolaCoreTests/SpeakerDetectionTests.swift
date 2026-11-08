import ArgmaxCore
import Foundation
import os
import Testing
@preconcurrency import SpeakerKit
@testable import ParolaCore

@Suite("Speaker detection")
struct SpeakerDetectionTests {
    private struct Stop: Error {}

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-speakers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private let oneSegment = Transcript(
        segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.")],
        language: "en", modelName: "m"
    )

    @Test("SpeakerKit's Hub resolves to the folder the store counts and deletes, not its Documents default")
    func speakerKitLandsInTheModelsFolder() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ModelStore(modelsDirectory: dir)

        let config = DiarizationService.speakerKitConfig(downloadBase: store.directory)
        let location = ModelDownloader(config: config.modelDownloadConfig).localRepoLocation()

        #expect(location.standardizedFileURL.path == store.speakerKitDirectory.standardizedFileURL.path)
    }

    @Test("a first run checks for room before SpeakerKit fetches anything, then hands it the models folder")
    func roomCheckComesBeforeTheDownload() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bases = OSAllocatedUnfairLock(initialState: [URL]())
        let loader: DiarizationService.KitLoader = { base, _ in
            bases.withLock { $0.append(base) }
            throw Stop()
        }
        let audio = dir.appendingPathComponent("none.wav")

        let full = ModelStore(modelsDirectory: dir.appendingPathComponent("full"), diskSpace: DiskSpace.fixed(0))
        await #expect(throws: ParolaError.self) {
            _ = try await DiarizationService(store: full, loadKit: loader).diarize(transcript: oneSegment, audioURL: audio)
        }
        #expect(bases.withLock { $0 }.isEmpty)

        let roomy = ModelStore(modelsDirectory: dir.appendingPathComponent("roomy"), diskSpace: DiskSpace.fixed(50_000_000_000))
        await #expect(throws: ParolaError.self) {
            _ = try await DiarizationService(store: roomy, loadKit: loader).diarize(transcript: oneSegment, audioURL: audio)
        }
        #expect(bases.withLock { $0 } == [roomy.directory])
    }
}
