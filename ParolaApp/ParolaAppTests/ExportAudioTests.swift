import Foundation
import Testing
@testable import Parola
import ParolaCore

@MainActor
@Suite("Export audio")
struct ExportAudioTests {

    private func makeEntry(audioFilename: String?, bytes: Data = Data((0..<4096).map { UInt8($0 % 251) })) throws -> (LibraryEntry, URL) {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("export-audio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        if let audioFilename { try bytes.write(to: bundle.appendingPathComponent(audioFilename)) }
        let manifest = ParolaDocument.Manifest(
            originalAudioName: "talk.mp4", modelName: "stub", language: "en", audioFilename: audioFilename
        )
        return (LibraryEntry(id: "entry", bundleURL: bundle, manifest: manifest), bundle)
    }

    @Test("the copy holds the stored file byte for byte, under the name asked for")
    func copyIsByteForByte() throws {
        let bytes = Data((0..<10_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let (entry, bundle) = try makeEntry(audioFilename: "audio.mp4", bytes: bytes)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("export-audio-out-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: target) }

        try AppModel.copyStoredAudio(of: entry, to: target)

        #expect(try Data(contentsOf: target) == bytes)
        #expect(try Data(contentsOf: bundle.appendingPathComponent("audio.mp4")) == bytes)
    }

    @Test("a copy over the entry's own file is refused and leaves the file alone")
    func neverOverwritesTheEntrysOwnMedia() throws {
        let bytes = Data(repeating: 9, count: 2048)
        let (entry, bundle) = try makeEntry(audioFilename: "audio.m4a", bytes: bytes)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let own = bundle.appendingPathComponent("audio.m4a")

        #expect(throws: (any Error).self) { try AppModel.copyStoredAudio(of: entry, to: own) }
        #expect(try Data(contentsOf: own) == bytes)
    }

    @Test("an entry without stored audio, or whose file is gone, has nothing to export")
    func noMediaMeansNothingToExport() throws {
        let (subtitles, bundle) = try makeEntry(audioFilename: nil)
        defer { try? FileManager.default.removeItem(at: bundle) }
        #expect(!AppModel.hasStoredAudio(subtitles))
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("export-audio-none-\(UUID().uuidString)")
        #expect(throws: (any Error).self) { try AppModel.copyStoredAudio(of: subtitles, to: target) }
        #expect(!FileManager.default.fileExists(atPath: target.path))

        let (gone, goneBundle) = try makeEntry(audioFilename: "audio.m4a")
        defer { try? FileManager.default.removeItem(at: goneBundle) }
        try FileManager.default.removeItem(at: goneBundle.appendingPathComponent("audio.m4a"))
        #expect(AppModel.hasStoredAudio(gone))
        #expect(throws: (any Error).self) { try AppModel.copyStoredAudio(of: gone, to: target) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }
}
