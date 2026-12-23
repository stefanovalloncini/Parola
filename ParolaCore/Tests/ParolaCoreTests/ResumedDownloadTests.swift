import CryptoKit
import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Downloads that broke off, went bad or ran out of room")
struct ResumedDownloadTests {
    private static let model = "cohere_transcribe-2.0-nano"
    private static let weights = "q8/cohere_encoder_v3.mlmodelc/weights/weight.bin"

    /// A hub with one big weights file that carries its checksum, and small files that carry git's name for them.
    private struct Hub {
        let source: ModelDownloadSource
        let files: [String: Data]
        let ranges = OSAllocatedUnfairLock(initialState: [String?]())
        let fetched = OSAllocatedUnfairLock(initialState: [String]())

        init(weights: Data) throws {
            source = try #require(ModelCatalog.variant(id: ResumedDownloadTests.model)).downloadSource
            var files: [String: Data] = [:]
            for entry in try #require(source.pin).include {
                if entry.hasSuffix("/") {
                    files[entry + "coremldata.bin"] = Data(entry.utf8)
                } else {
                    files[entry] = Data("{}".utf8)
                }
            }
            files[ResumedDownloadTests.weights] = weights
            self.files = files
        }

        private var listing: String {
            let entries = files.sorted { $0.key < $1.key }.map { path, body -> [String: Any] in
                var entry: [String: Any] = ["type": "file", "path": path, "size": body.count, "oid": HuggingFaceDownloader.gitBlobID(of: body)]
                if path == ResumedDownloadTests.weights {
                    entry["lfs"] = ["oid": SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()]
                }
                return entry
            }
            return String(decoding: try! JSONSerialization.data(withJSONObject: entries), as: UTF8.self)
        }

        /// `stallingAfter` sends that many bytes of the weights and then nothing.
        func stub(stallingAfter count: Int? = nil, refusing refused: String? = nil) -> HubStub {
            let listing = listing, files = files, ranges = ranges, fetched = fetched
            return HubStub { request in
                guard let path = request.url?.path else { return .status(400) }
                if path.hasPrefix("/api/models/") { return .ok(listing) }
                guard let name = files.keys.first(where: { path.hasSuffix("/" + $0) }), let body = files[name] else { return .status(404) }
                fetched.withLock { $0.append(name) }
                if name == refused { return .status(404) }
                guard name == ResumedDownloadTests.weights else { return .respond(status: 200, body: body, headers: [:]) }
                let range = request.value(forHTTPHeaderField: "Range")
                ranges.withLock { $0.append(range) }
                let start = range.flatMap { Int($0.dropFirst("bytes=".count).dropLast()) } ?? 0
                let headers = range == nil ? [:] : ["Content-Range": "bytes \(start)-\(body.count - 1)/\(body.count)"]
                let status = range == nil ? 200 : 206
                if let count { return .stall(status: status, body: body.subdata(in: start..<count), headers: headers) }
                return .respond(status: status, body: body.subdata(in: start..<body.count), headers: headers)
            }
        }

        func fetch(into store: ModelStore, _ stub: HubStub, progress: (@Sendable (Double) -> Void)? = nil) async throws {
            _ = try await store.fetchFiles(of: source, model: ResumedDownloadTests.model, urlSession: stub.makeSession(), progress: progress)
        }
    }

    private func makeStore() throws -> (ModelStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("parola-resumed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (ModelStore(modelsDirectory: directory, managedConfiguration: ManagedConfiguration(plistOverride: [:])), directory)
    }

    private static func bytes(_ count: Int, seed: UInt8 = 0) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31) &+ seed })
    }

    private func reason(in store: ModelStore) -> IncompleteModel.Reason? {
        ModelStore(modelsDirectory: store.directory, managedConfiguration: ManagedConfiguration(plistOverride: [:])).scan().incomplete[Self.model]?.reason
    }

    @Test("a download stopped inside a file goes on from the bytes that had landed, with nothing but the disk to go by")
    func goesOnFromTheBytes() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let body = Self.bytes(300_000)
        let hub = try Hub(weights: body)
        let halfway = TestSignal()
        let stopped = GuardedTask {
            try await hub.fetch(into: store, hub.stub(stallingAfter: 200_000)) { if $0 > 0.6 { halfway.fire() } }
        }
        let landed = await halfway.wait("two thirds of the weights")
        stopped.cancel()
        await #expect(throws: CancellationError.self) { try await stopped.value("the stopped download") }
        try #require(landed)
        #expect(!store.isInstalled(Self.model))
        #expect(reason(in: store) == .interrupted)

        let first = OSAllocatedUnfairLock<Double?>(initialState: nil)
        try await hub.fetch(into: ModelStore(modelsDirectory: directory), hub.stub()) { fraction in first.withLock { $0 = $0 ?? fraction } }

        #expect(first.withLock { $0 ?? 0 } > 0.6, "the first report counts the bytes held, so the speed isn't made of them")
        #expect(hub.ranges.withLock { $0 } == [nil, "bytes=200000-"])
        #expect(try Data(contentsOf: store.installedURL(for: Self.model).appendingPathComponent(Self.weights)) == body)
        #expect(store.isInstalled(Self.model))
        #expect(reason(in: store) == nil)
    }

    @Test("no request of a download nobody agreed to uses an expensive or limited line", arguments: [true, false])
    func requestsStayOffMeteredLines(agreed: Bool) async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = try Hub(weights: Self.bytes(1_000)), answers = hub.stub()
        let lines = OSAllocatedUnfairLock(initialState: [Bool]())
        let stub = HubStub { request in
            lines.withLock { $0 += [request.allowsExpensiveNetworkAccess, request.allowsConstrainedNetworkAccess] }
            return answers.route(request)
        }
        try await MeteredLines.$allowed.withValue(agreed) { try await hub.fetch(into: store, stub) }
        #expect(lines.withLock { $0.count } == 2 * (hub.files.count + 1))
        #expect(lines.withLock { $0.allSatisfy { $0 == agreed } })
    }

    @Test("a repository that changed between two tries is fetched as it is now, never mixed with the files of before")
    func changedRepositoryIsNotMixed() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = try Hub(weights: Self.bytes(60_000)), after = try Hub(weights: Self.bytes(60_000, seed: 1))
        let folder = store.installedURL(for: Self.model), last = "q8/vocab.json"
        let stopping = before.stub(refusing: last)
        await #expect(throws: (any Error).self) { try await before.fetch(into: store, stopping) }
        try #require(FileManager.default.fileExists(atPath: folder.appendingPathComponent(Self.weights).path))

        try await after.fetch(into: store, after.stub())
        #expect(after.fetched.withLock { Set($0) } == [Self.weights, last])
        #expect(try Data(contentsOf: folder.appendingPathComponent(Self.weights)) == Self.bytes(60_000, seed: 1))
        #expect(store.isInstalled(Self.model))
    }

    @Test("bytes left by an earlier try that don't fit are thrown away, and the file comes down whole")
    func wrongBytesStartAgain() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let body = Self.bytes(50_000)
        let hub = try Hub(weights: body)
        let halfway = TestSignal()
        let stopped = GuardedTask {
            try await hub.fetch(into: store, hub.stub(stallingAfter: 40_000)) { if $0 > 0.6 { halfway.fire() } }
        }
        let landed = await halfway.wait("most of the weights")
        stopped.cancel()
        await #expect(throws: CancellationError.self) { try await stopped.value("the stopped download") }
        try #require(landed)
        let parts = store.installedURL(for: Self.model).appendingPathComponent(HuggingFaceDownloader.partsDirectoryName)
        for name in try FileManager.default.contentsOfDirectory(atPath: parts.path) {
            try Data(repeating: 9, count: 40_000).write(to: parts.appendingPathComponent(name))
        }

        try await hub.fetch(into: store, hub.stub())

        #expect(hub.ranges.withLock { $0 } == [nil, "bytes=40000-", nil])
        #expect(try Data(contentsOf: store.installedURL(for: Self.model).appendingPathComponent(Self.weights)) == body)
    }

    @Test("a model with a file cut short is never read as installed, and only that file comes down again")
    func damagedFileIsNeverUsed() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let body = Self.bytes(60_000)
        let hub = try Hub(weights: body)
        try await hub.fetch(into: store, hub.stub())
        #expect(store.isInstalled(Self.model))
        let file = store.installedURL(for: Self.model).appendingPathComponent(Self.weights)

        try body.prefix(10_000).write(to: file)
        #expect(!store.isInstalled(Self.model))
        #expect(reason(in: store) == .damaged)

        hub.fetched.withLock { $0 = [] }
        try await hub.fetch(into: store, hub.stub())
        #expect(hub.fetched.withLock { $0 } == [Self.weights])
        #expect(try Data(contentsOf: file) == body)
        #expect(store.isInstalled(Self.model))
    }

    @Test("a check asked for finds the file whose bytes changed at the same size, and giving it up keeps the rest")
    func recheckFindsChangedBytes() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = try Hub(weights: Self.bytes(60_000))
        try await hub.fetch(into: store, hub.stub())
        let folder = store.installedURL(for: Self.model)
        try Self.bytes(60_000, seed: 1).write(to: folder.appendingPathComponent(Self.weights))

        #expect(try !store.recheck(variant: Self.model))
        #expect(!store.isInstalled(Self.model))
        try await store.discardUnfinishedDownload(variant: Self.model)
        #expect(!store.isInstalled(Self.model), "the check found it damaged, so giving up doesn't make it whole")
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("q8/vocab.json").path))

        hub.fetched.withLock { $0 = [] }
        try await hub.fetch(into: store, hub.stub())
        #expect(hub.fetched.withLock { $0 } == [Self.weights])
        #expect(try Data(contentsOf: folder.appendingPathComponent(Self.weights)) == Self.bytes(60_000))
    }

    @Test("a check of a whole model leaves it installed, and one with no checksums to go by does so again once given up")
    func recheckOfAWholeModel() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = try Hub(weights: Self.bytes(60_000))
        try await hub.fetch(into: store, hub.stub())
        #expect(try store.recheck(variant: Self.model))
        #expect(store.isInstalled(Self.model))

        let folder = store.installedURL(for: Self.model)
        try FileManager.default.removeItem(at: folder.appendingPathComponent(HuggingFaceDownloader.manifestFilename))
        #expect(try !store.recheck(variant: Self.model))
        #expect(!store.isInstalled(Self.model))
        await #expect(throws: (any Error).self) { try await hub.fetch(into: store, HubStub { _ in .status(404) }) }
        try await store.discardUnfinishedDownload(variant: Self.model)
        #expect(store.isInstalled(Self.model))

        #expect(try !store.recheck(variant: Self.model))
        store.endUnfinishedChecks()
        #expect(store.isInstalled(Self.model), "a quit during the check doesn't cost the model either")
    }

    @Test("giving up a repair keeps the model that was there, with or without a list of its files", arguments: [true, false])
    func givingUpARepairKeepsTheModel(hasList: Bool) async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = try Hub(weights: Self.bytes(300_000))
        try await hub.fetch(into: store, hub.stub())
        let folder = store.installedURL(for: Self.model), vocabulary = folder.appendingPathComponent("q8/vocab.json")
        if !hasList { try FileManager.default.removeItem(at: folder.appendingPathComponent(HuggingFaceDownloader.manifestFilename)) }
        try FileManager.default.removeItem(at: folder.appendingPathComponent(Self.weights))

        let halfway = TestSignal()
        let repair = GuardedTask {
            try await hub.fetch(into: store, hub.stub(stallingAfter: 200_000)) { if $0 > 0.6 { halfway.fire() } }
        }
        let landed = await halfway.wait("two thirds of the weights")
        repair.cancel()
        await #expect(throws: CancellationError.self) { try await repair.value("the repair") }
        try #require(landed)
        #expect(reason(in: store) == .damaged, "still a model of the person's, not a download they began")
        try await store.discardUnfinishedDownload(variant: Self.model)

        #expect(FileManager.default.fileExists(atPath: vocabulary.path))
        #expect(!HuggingFaceDownloader.holdsParts(at: folder))
        #expect(reason(in: store) == .damaged)
        try await hub.fetch(into: store, hub.stub())
        #expect(store.isInstalled(Self.model))
    }

    @Test("a repair given up before its first answer keeps the model, through the store's own way in")
    func repairWithNoLineThenGivenUp() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = try Hub(weights: Self.bytes(60_000))
        try await hub.fetch(into: store, hub.stub())
        let folder = store.installedURL(for: Self.model)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("q8/vocab.json"))
        let registry = EngineRegistry()
        await registry.register(
            engineID: CohereTranscriber.engineID, capabilities: CohereTranscriber.capabilities, factory: { CohereTranscriber(modelStore: $0) }
        ) { _, _, _ in throw URLError(.notConnectedToInternet) }

        await #expect(throws: (any Error).self) { _ = try await store.download(variant: Self.model, registry: registry) }
        #expect(reason(in: store) == .damaged)
        try await store.discardUnfinishedDownload(variant: Self.model)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(Self.weights).path))
    }

    @Test("a disk that fills up leaves no half file behind and no model that reads as installed")
    func fullDiskLeavesNothingHalfDone() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = try Hub(weights: Self.bytes(60_000))
        let failure = await #expect(throws: ParolaError.self) {
            try await PartDownload.$write.withValue({ handle, data in
                guard data.count < 60_000 else { throw CocoaError(.fileWriteOutOfSpace) }
                try handle.write(contentsOf: data)
            }) {
                try await hub.fetch(into: store, hub.stub())
            }
        }
        guard case .modelDownloadFailed(_, FixedFailureText.downloadDiskFull)? = failure else {
            Issue.record("expected a full disk, got \(String(describing: failure))")
            return
        }
        let folder = store.installedURL(for: Self.model)
        #expect(!store.isInstalled(Self.model))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(HuggingFaceDownloader.partsDirectoryName).path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(Self.weights).path))

        try await store.discardUnfinishedDownload(variant: Self.model)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("a Whisper model brings the tokenizer it needs to where WhisperKit looks, and only once")
    func tokenizerComesWithTheModel() async throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let folder = store.installedURL(for: "openai_whisper-tiny")
        for (bundle, output, shape) in [("TextDecoder", "logits", "[1, 1, 51865]"), ("AudioEncoder", "encoder_output_embeds", "[1, 384, 1, 1500]")] {
            let url = folder.appendingPathComponent("\(bundle).mlmodelc")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data(#"[{"outputSchema":[{"name":"\#(output)","shape":"\#(shape)"}]}]"#.utf8).write(to: url.appendingPathComponent("metadata.json"))
        }
        let hub = HubStub { request in
            guard let path = request.url?.path else { return .status(400) }
            guard path.hasPrefix("/api/models/") else { return .ok("{}") }
            let names = AddedModelCheck.tokenizerFiles + ["pytorch_model.bin"]
            return .ok("[" + names.map { #"{"type":"file","path":"\#($0)","size":2}"# }.joined(separator: ",") + "]")
        }
        await store.fetchTokenizer(forWhisperAt: folder, urlSession: hub.makeSession())
        #expect(AddedModelCheck.missingTokenizerFiles(in: folder, tokenizerCache: store.tokenizerCacheDirectory).isEmpty)
        #expect(hub.requests.allSatisfy { !$0.path.hasSuffix(".bin") && $0.path.contains("openai/whisper-tiny") })
        let asked = hub.requests.count
        await store.fetchTokenizer(forWhisperAt: folder, urlSession: hub.makeSession())
        #expect(hub.requests.count == asked)
    }

    @Test("a models folder on a disk that is away is said, and nothing is fetched")
    func folderOnADiskThatIsAway() async throws {
        let store = ModelStore(modelsDirectory: URL(fileURLWithPath: "/dev/null/parola-models"), managedConfiguration: ManagedConfiguration(plistOverride: [:]))
        #expect(store.scan().folderIsAway)
        let (present, directory) = try makeStore()
        let models = directory.appendingPathComponent("Models")
        let inside = ModelStore(modelsDirectory: models, managedConfiguration: ManagedConfiguration(plistOverride: [:]))
        #expect(!inside.scan().folderIsAway)
        try FileManager.default.removeItem(at: models)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        #expect(inside.scan().folderIsAway, "a disk that goes after the first look is noticed, with no model on it either")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(!present.scan().folderIsAway)
        try FileManager.default.removeItem(at: directory)
        #expect(!present.scan().folderIsAway, "a folder deleted in the Finder is made again")
        #expect(FileManager.default.fileExists(atPath: directory.path))
        let failure = await #expect(throws: ParolaError.self) { _ = try await store.download(variant: Self.model) }
        guard case .modelDownloadFailed(_, FixedFailureText.modelsFolderAway)? = failure else {
            Issue.record("expected the folder to be away, got \(String(describing: failure))")
            return
        }
    }
}
