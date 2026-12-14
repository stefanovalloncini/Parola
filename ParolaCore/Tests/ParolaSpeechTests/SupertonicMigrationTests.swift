import Foundation
import Testing
import os
import ParolaCore
import ParolaTestSupport
@testable import ParolaSpeech

@Suite("SupertonicMigration")
struct SupertonicMigrationTests {
    /// What an install made before the `_v2` bundles holds.
    private static let earlierPart = VoiceDownloadPart(
        repo: "FluidInference/supertonic-3-coreml",
        revision: "512104b0229d08fab9f1e8e9e5280858231cc4fc",
        include: [
            "TextEncoder.mlmodelc/",
            "DurationPredictor.mlmodelc/",
            "Vocoder.mlmodelc/",
            "VectorEstimatorVariants/VectorEstimator_L128_int4.mlmodelc/",
            "VectorEstimatorVariants/VectorEstimator_L256_int4.mlmodelc/",
            "VectorEstimatorVariants/VectorEstimator_L512_int4.mlmodelc/",
            "tts.json",
            "unicode_indexer.json",
        ] + VoiceCatalog.supertonicVoiceNames.map { "voice_styles/\($0).json" },
        installDirectory: "FluidInference/supertonic-3",
        sizeBytes: 171_567_149
    )

    private static let dropped = [
        "TextEncoder.mlmodelc",
        "DurationPredictor.mlmodelc",
        "VectorEstimatorVariants/VectorEstimator_L128_int4.mlmodelc",
        "VectorEstimatorVariants/VectorEstimator_L256_int4.mlmodelc",
        "VectorEstimatorVariants/VectorEstimator_L512_int4.mlmodelc",
    ]

    private struct Rig {
        let directory: URL
        let store: VoiceStore
        let content: URL
    }

    private func rig(download: @escaping VoiceStore.Downloader = { _, _, _ in }) -> Rig {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("supertonic-migration-\(UUID().uuidString)", isDirectory: true)
        let defaults = temporaryDefaults("parola-supertonic-migration-")
        let modelStore = ModelStore(
            modelsDirectory: directory, defaults: defaults, managedConfiguration: ManagedConfiguration(storage: defaults)
        )
        let store = VoiceStore(
            modelStore: modelStore, isLicenceAcknowledged: { _ in true }, evict: { _ in },
            download: download, freeSpace: { _ in nil }
        )
        return Rig(directory: directory, store: store, content: store.contentURL(of: VoiceCatalog.supertonic.parts[0]))
    }

    private static func install(_ part: VoiceDownloadPart, at destination: URL) throws {
        let fm = FileManager.default
        for entry in part.include {
            let file = entry.hasSuffix("/")
                ? destination.appendingPathComponent(entry).appendingPathComponent("weights.bin")
                : destination.appendingPathComponent(entry)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
        try Data(part.revision.utf8).write(to: destination.appendingPathComponent(".parola-revision"))
    }

    private static func listing(of folder: URL) -> [String] {
        (FileManager.default.subpaths(atPath: folder.path) ?? []).sorted()
    }

    @Test("today's Supertonic files read as needing a download, and loading them fetches nothing")
    func earlierInstallNeedsDownload() async throws {
        let rig = rig()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        try Self.install(Self.earlierPart, at: rig.content)
        let before = Self.listing(of: rig.content)

        #expect(!rig.store.isInstalled(VoiceCatalog.supertonic))
        #expect(!rig.store.installedPacks().map(\.id).contains(VoiceCatalog.supertonicPackID))

        let voicesFolder = rig.store.root.appendingPathComponent("FluidInference", isDirectory: true)
        let refusal = await #expect(throws: (any Error).self) {
            _ = try await LiveSupertonicBackend.load(voicesFolder: voicesFolder)
        }
        #expect(String(describing: refusal).contains("networkDisabled"), Comment(rawValue: "\(String(describing: refusal))"))
        #expect(Self.listing(of: rig.content) == before)
    }

    @Test("the new set downloads beside today's files, which go once it is complete, and the voice is ready")
    func completeDownloadReplacesEarlierFiles() async throws {
        let oldFilesDuringDownload = OSAllocatedUnfairLock<[String]>(initialState: [])
        let rig = rig { part, destination, progress in
            oldFilesDuringDownload.withLock { seen in
                seen = Self.dropped.filter { FileManager.default.fileExists(atPath: destination.appendingPathComponent($0).path) }
            }
            try Self.install(part, at: destination)
            progress(1)
        }
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        try Self.install(Self.earlierPart, at: rig.content)

        try await rig.store.download(VoiceCatalog.supertonic)

        #expect(oldFilesDuringDownload.withLock { $0 } == Self.dropped)
        for path in Self.dropped {
            #expect(!FileManager.default.fileExists(atPath: rig.content.appendingPathComponent(path).path), Comment(rawValue: path))
        }
        #expect(rig.store.isInstalled(VoiceCatalog.supertonic))
        #expect(rig.store.installedPacks().map(\.id).contains(VoiceCatalog.supertonicPackID))
        let include = VoiceCatalog.supertonic.parts[0].include
        let unexpected = Self.listing(of: rig.content).filter { path in
            let named = include.contains(path) || include.contains(path + "/") || include.contains { $0.hasPrefix(path + "/") }
            let inside = include.contains { $0.hasSuffix("/") && path.hasPrefix($0) }
            return !(named || inside || path == ".parola-revision")
        }
        #expect(unexpected.isEmpty, Comment(rawValue: unexpected.joined(separator: ", ")))
    }

    private static func write(_ paths: [String], under folder: URL) throws {
        for path in paths {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
    }

    private static func exists(_ path: String, in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path)
    }

    @Test("at launch, only what the earlier pin named and the new one doesn't goes; the new pin's files and unknown files stay")
    func launchRemovesOnlyEarlierFiles() async throws {
        let rig = rig()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        try Self.install(Self.earlierPart, at: rig.content)
        let kept = [
            "TextEncoder_v2.mlmodelc/weights.bin",
            "VectorEstimatorVariants/VectorEstimator_v2_L128_int4.mlmodelc/weights.bin",
            "notes.txt",
            "VectorEstimatorVariants/mine.bin",
            "Vocoder.mlmodelc/weights.bin",
            "tts.json",
            "voice_styles/F1.json",
            ".parola-revision",
        ]
        try Self.write(Array(kept.prefix(4)), under: rig.content)
        let outside = rig.store.root.appendingPathComponent("FluidInference/TextEncoder.mlmodelc/weights.bin")
        try Self.write(["FluidInference/TextEncoder.mlmodelc/weights.bin"], under: rig.store.root)

        await rig.store.removeSupersededFiles()

        let stayed = Self.dropped.filter { Self.exists($0, in: rig.content) }
        let lost = kept.filter { !Self.exists($0, in: rig.content) }
        #expect(stayed.isEmpty, Comment(rawValue: stayed.joined(separator: ", ")))
        #expect(lost.isEmpty, Comment(rawValue: lost.joined(separator: ", ")))
        #expect(FileManager.default.fileExists(atPath: outside.path))

        await rig.store.removeSupersededFiles()
        let lostOnSecondRun = kept.filter { !Self.exists($0, in: rig.content) }
        #expect(lostOnSecondRun.isEmpty, Comment(rawValue: lostOnSecondRun.joined(separator: ", ")))
    }

    @Test("the launch clean-up waits for a Supertonic download in flight")
    func launchCleanUpWaitsForDownload() async throws {
        let started = TestSignal()
        let release = TestSignal()
        let rig = rig { part, destination, _ in
            started.fire()
            await release.wait("the test to release the download")
            try Self.install(part, at: destination)
        }
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        try Self.install(Self.earlierPart, at: rig.content)

        let download = GuardedTask { try await rig.store.download(VoiceCatalog.supertonic) }
        await started.wait("the download to start")
        let cleanUp = GuardedTask { await rig.store.removeSupersededFiles() }
        for _ in 0..<50 { await Task.yield() }
        let presentDuringDownload = Self.dropped.filter { Self.exists($0, in: rig.content) }
        let cleanUpFinishedEarly = cleanUp.isFinished
        release.fire()
        _ = try await download.value("the download")
        _ = try await cleanUp.value("the clean-up")

        #expect(presentDuringDownload == Self.dropped)
        #expect(!cleanUpFinishedEarly)
        let stayed = Self.dropped.filter { Self.exists($0, in: rig.content) }
        #expect(stayed.isEmpty, Comment(rawValue: stayed.joined(separator: ", ")))
        #expect(rig.store.isInstalled(VoiceCatalog.supertonic))
    }
}
