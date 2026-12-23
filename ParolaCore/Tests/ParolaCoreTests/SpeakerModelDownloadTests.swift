import CryptoKit
import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Speaker models on their way")
struct SpeakerModelDownloadTests {
    private static let weights = "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/weights/weight.bin"
    private static let files: [String: Data] = [
        weights: Data((0..<60_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }),
        "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/weights/weight.bin": Data("preprocessor".utf8),
        "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/weights/weight.bin": Data("segmenter".utf8),
        "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/weights/weight.bin": Data("clusterer".utf8),
    ]

    private let fetched = OSAllocatedUnfairLock(initialState: [String]())

    private func hub(stallingAfter count: Int? = nil) -> HubStub {
        HubStub { [fetched] request in
            guard let path = request.url?.path else { return .status(400) }
            if path.hasPrefix("/api/models/") {
                let entries = Self.files.sorted { $0.key < $1.key }.map { path, body -> [String: Any] in
                    let checksum = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
                    return ["type": "file", "path": path, "size": body.count, "lfs": ["oid": checksum]]
                }
                return .respond(status: 200, body: try! JSONSerialization.data(withJSONObject: entries), headers: [:])
            }
            guard let name = Self.files.keys.first(where: { path.hasSuffix("/" + $0) }), let body = Self.files[name] else { return .status(404) }
            let range = request.value(forHTTPHeaderField: "Range")
            fetched.withLock { $0.append(name + (range.map { " " + $0 } ?? "")) }
            let start = range.flatMap { Int($0.dropFirst("bytes=".count).dropLast()) } ?? 0
            let headers = range == nil ? [:] : ["Content-Range": "bytes \(start)-\(body.count - 1)/\(body.count)"]
            if let count, name == Self.weights { return .stall(status: 200, body: body.prefix(count), headers: headers) }
            return .respond(status: range == nil ? 200 : 206, body: body.subdata(in: start..<body.count), headers: headers)
        }
    }

    private func makeStore() throws -> (ModelStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("speaker-models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ModelStore(
            modelsDirectory: directory, managedConfiguration: ManagedConfiguration(plistOverride: [:]), diskSpace: DiskSpace.fixed(50_000_000_000)
        )
        return (store, directory)
    }

    @Test("a download cut short is never used, says what is here, and goes on from its bytes")
    func goesOn() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = hub(stallingAfter: 40_000).makeSession()
        let halfway = TestSignal()
        let stopped = GuardedTask {
            try await store.download(.file, urlSession: session) { if $0 > 0.5 { halfway.fire() } }
        }
        let landed = await halfway.wait("most of the weights")
        stopped.cancel()
        await #expect(throws: CancellationError.self) { try await stopped.value("the stopped download") }
        try #require(landed)
        #expect(!store.isInstalled(.file))
        #expect(store.incomplete(.file)?.reason == .interrupted)
        #expect(store.incomplete(.file)?.heldBytes ?? 0 >= 40_000)

        fetched.withLock { $0 = [] }
        try await store.download(.file, urlSession: hub().makeSession())
        #expect(fetched.withLock { $0.contains(Self.weights + " bytes=40000-") })
        #expect(store.isInstalled(.file))
        #expect(store.incomplete(.file) == nil)
    }

    @Test("a file cut short later is not used, and only that file comes down again")
    func damagedFile() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.download(.file, urlSession: hub().makeSession())
        let file = store.directory(of: .file).appendingPathComponent(Self.weights)
        try Data("short".utf8).write(to: file)
        #expect(!store.isInstalled(.file))
        #expect(store.incomplete(.file)?.reason == .damaged)

        fetched.withLock { $0 = [] }
        try await store.download(.file, urlSession: hub().makeSession())
        #expect(fetched.withLock { $0 } == [Self.weights])
        #expect(try Data(contentsOf: file) == Self.files[Self.weights])
    }

    @Test("the models an earlier version of Parola downloaded are used as they are")
    func earlierInstallStays() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        for (name, body) in Self.files {
            let file = store.directory(of: .file).appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: file)
        }
        #expect(store.isInstalled(.file))
        #expect(store.incomplete(.file) == nil)
        try await store.download(.file, urlSession: hub().makeSession())
        #expect(fetched.withLock { $0.isEmpty })
    }

    @Test("a cancelled run leaves the download it began to finish, and a cancelled download doesn't cancel the run")
    func runAndDownloadDoNotCancelEachOther() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let transcript = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.")], language: "en", modelName: "m")
        let audio = directory.appendingPathComponent("none.wav")
        let arriving = UninterruptibleGate()
        defer { arriving.open() }
        let finished = TestSignal()
        let service = DiarizationService(store: store) { _, _ in throw CancellationError() }
        await service.useFetch(ahead: true) { _ in
            await arriving.wait()
            if !Task.isCancelled { finished.fire() }
        }
        let models = try #require(await service.fetchAhead())
        let run = GuardedTask { try await service.diarize(transcript: transcript, audioURL: audio, models: models) }
        await arriving.arrivals.wait(atLeast: 1, "the download to begin")
        run.cancel()
        await #expect(throws: CancellationError.self) { _ = try await run.value("the cancelled run") }
        arriving.open()
        #expect(await finished.wait("the download to finish on its own"))

        await service.useFetch(ahead: true) { _ in
            throw ParolaError.modelDownloadFailed("Speaker detection", underlying: FixedFailureText.downloadCancelled)
        }
        let given = try #require(await service.fetchAhead())
        await #expect(throws: ParolaError.self) { _ = try await service.diarize(transcript: transcript, audioURL: audio, models: given) }
    }
}
