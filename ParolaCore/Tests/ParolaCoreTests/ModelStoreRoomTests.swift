import Foundation
import Testing
import ParolaTestSupport
@testable import ParolaCore

@Suite("Model download room", .logFacade)
struct ModelStoreRoomTests {
    private static let variant = "openai_whisper-large-v3"

    private final class Fetches: @unchecked Sendable {
        // @unchecked is safe: the lock guards the only field.
        private let lock = NSLock()
        private var fetched = 0

        var count: Int { lock.withLock { fetched } }
        func record() { lock.withLock { fetched += 1 } }
    }

    private func makeStore(freeBytes: Int64) throws -> ModelStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-room-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return ModelStore(modelsDirectory: dir, diskSpace: DiskSpace.fixed(freeBytes, volumeName: "Macintosh HD"))
    }

    @Test("free space asked again through the same URL answers what is free now")
    func freeSpaceIsNeverKept() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-room-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let before = await Task.detached { DiskSpace.freeBytes(at: folder) }.value
        try Data(repeating: 7, count: 64_000_000).write(to: folder.appendingPathComponent("filler"))
        let after = await Task.detached { DiskSpace.freeBytes(at: folder) }.value

        #expect(try #require(before) != #require(after))
    }

    @Test("a disk macOS gives no purgeable figure for counts by its plain one, and a full one is full")
    func freeSpaceOnOtherDisks() {
        #expect(DiskSpace.usable(important: 0, plain: 700_000_000) == 700_000_000)
        #expect(DiskSpace.usable(important: 900, plain: 700) == 900)
        #expect(DiskSpace.usable(important: 0, plain: 0) == 0)
        #expect(DiskSpace.usable(important: nil, plain: nil) == nil)
    }

    private func makeRegistry(counting fetches: Fetches) async -> EngineRegistry {
        let registry = EngineRegistry()
        await registry.register(
            engineID: .whisperKit,
            capabilities: .whisperKitDefaults,
            factory: { _ in fatalError("factory unused") },
            downloader: { variant, store, _ in
                fetches.record()
                let destination = store.installedURL(for: variant)
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                try Data("weights".utf8).write(to: destination.appendingPathComponent("model.bin"))
                return destination
            }
        )
        return registry
    }

    @Test("a download that does not fit is refused with its sizes, before any fetch, and creates no install folder")
    func refusesWhenItDoesNotFit() async throws {
        let store = try makeStore(freeBytes: 2_100_000_000)
        let fetches = Fetches()
        let registry = await makeRegistry(counting: fetches)

        do {
            _ = try await store.download(variant: Self.variant, registry: registry)
            Issue.record("a download that doesn't fit went ahead")
        } catch ParolaError.notEnoughDiskSpace(let model, let neededBytes, let freeBytes, let volume) {
            #expect(model == "Whisper Large v3")
            #expect(neededBytes == 4_000_000_000)
            #expect(freeBytes == 2_100_000_000)
            #expect(volume == "Macintosh HD")
        }

        #expect(fetches.count == 0)
        #expect(!FileManager.default.fileExists(atPath: store.installedURL(for: Self.variant).path))
    }

    @Test("a download that fits goes ahead")
    func fitsAndFetches() async throws {
        let store = try makeStore(freeBytes: 4_000_000_000)
        let fetches = Fetches()
        let registry = await makeRegistry(counting: fetches)

        _ = try await store.download(variant: Self.variant, registry: registry)

        #expect(fetches.count == 1)
        #expect(store.isInstalled(Self.variant))
    }
}
