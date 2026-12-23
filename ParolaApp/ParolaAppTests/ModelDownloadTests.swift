import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Model download beside the app")
struct ModelDownloadTests {
    private static let apple = "apple-speech-analyzer"
    private static let better = "openai_whisper-large-v3_turbo"
    private static let tiny = "openai_whisper-tiny"

    private func makeModel() -> AppModel {
        AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("model-download"))
    }

    @Test("a download leaves the page up and the model in use where it is")
    func runsBesideHome() async {
        let model = makeModel()
        model.settings.selectedModel = Self.apple
        let gate = AsyncStream<Void>.makeStream()
        model.modelDownloadOperation = { _, progress in
            progress(0.4)
            for await _ in gate.stream { break }
        }
        #expect(model.downloadModel(Self.better, replacing: Self.apple))
        await waitUntil { model.modelDownload.lane.current?.fraction == 0.4 }
        #expect(model.phase == .idle)
        #expect(model.isBrowsingLibrary)
        #expect(model.settings.selectedModel == Self.apple)

        gate.continuation.yield()
        await waitUntil { model.modelDownload.arrivedID == Self.better }
        #expect(model.modelDownload.lane.downloads.isEmpty)
        #expect(model.isBrowsingLibrary)
    }

    @Test("the new model takes over when it lands, unless another was picked meanwhile; a second pick of it counts from then")
    func takesOverOnArrival() async {
        let download = ModelDownload(defaults: temporaryDefaults(), offeredID: Self.better)
        func fetch(replacing current: String?) async {
            download.start(Self.better, replacing: current) { _ in } ended: { _ in }
            await download.settled(Self.better)
        }
        await fetch(replacing: Self.apple)
        #expect(download.arrived(Self.better, selected: Self.apple) == Self.better)
        await fetch(replacing: Self.apple)
        #expect(download.arrived(Self.better, selected: Self.tiny) == nil)
        await fetch(replacing: nil)
        #expect(download.arrived(Self.better, selected: Self.apple) == nil, "fetched to have at hand")

        #expect(download.start(Self.better, replacing: nil) { _ in } ended: { _ in })
        #expect(!download.start(Self.better, replacing: Self.apple) { _ in } ended: { _ in })
        await download.settled(Self.better)
        #expect(download.arrived(Self.better, selected: Self.apple) == Self.better)
    }

    @Test("a download that fails keeps the model in use and says why; a cancelled one says nothing")
    func stoppedDownloadKeepsTheModel() async {
        let model = makeModel()
        model.settings.selectedModel = Self.apple
        model.modelDownloadOperation = { _, _ in throw URLError(.badServerResponse) }
        #expect(model.downloadModel(Self.better, replacing: Self.apple))
        await model.modelDownload.settled(Self.better)
        #expect(model.modelDownload.failures[Self.better] != nil)
        #expect(model.modelDownload.stoppedIDs == [Self.better])
        #expect(model.settings.selectedModel == Self.apple)

        model.modelDownloadOperation = { _, _ in try await Task.sleep(for: .seconds(60)) }
        #expect(model.downloadModel(Self.better, replacing: Self.apple))
        model.cancelModelDownload(Self.better)
        await model.modelDownload.settled(Self.better)
        #expect(model.modelDownload.failures.isEmpty)
        #expect(model.modelDownload.lane.downloads.isEmpty)
        #expect(model.settings.selectedModel == Self.apple)
    }

    @Test("Cancel on a run leaves the download beside it alone")
    func cancelSparesTheDownload() async {
        let model = makeModel()
        model.modelDownloadOperation = { _, _ in try await Task.sleep(for: .seconds(60)) }
        #expect(model.downloadModel(Self.better))
        await waitUntil { model.modelDownload.lane.current != nil }
        model.fileTranscribeTask = Task { try? await Task.sleep(for: .seconds(60)) }
        #expect(model.canCancel)
        model.cancelCurrentWork()
        #expect(model.modelDownload.lane.download(Self.better)?.isCancelled == false)
        model.cancelModelDownload(Self.better)
        await model.modelDownload.settled(Self.better)
    }

    @Test("the default stays chosen while its disk is away or its files need repair, and gives way only when it is truly gone")
    func defaultSurvivesWhatComesBack() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("default-survives-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ModelStore(modelsDirectory: root)
        let model = makeModel()
        model.settings.selectedModel = Self.tiny
        model.applyModelScan(ModelStore(modelsDirectory: URL(fileURLWithPath: "/dev/null/models")).scan())
        #expect(model.modelDownload.folderIsAway)
        #expect(model.settings.selectedModel == Self.tiny)

        let bundle = store.installedURL(for: Self.tiny).appendingPathComponent("AudioEncoder.mlmodelc")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        model.applyModelScan(store.scan())
        #expect(model.modelDownload.needsRepair(Self.tiny))
        #expect(model.settings.selectedModel == Self.tiny)

        try FileManager.default.removeItem(at: store.installedURL(for: Self.tiny))
        model.applyModelScan(store.scan())
        #expect(model.settings.selectedModel != Self.tiny)
        #expect(ModelCatalog.shippedVariant(id: model.settings.selectedModel) != nil)
    }

    @Test("deleting the default leaves one that works, and dictation and live text follow it instead of fetching the old one back")
    func deletingTheDefaultLeavesAWorkingOne() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("delete-default-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ModelStore(modelsDirectory: root)
        let folder = store.installedURL(for: Self.tiny)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 64).write(to: folder.appendingPathComponent("weights.bin"))
        let model = makeModel()
        model.applyModelScan(store.scan())
        model.settings.selectedModel = Self.tiny
        model.settings.dictationModelRaw = Self.tiny
        model.settings.liveTextModelRaw = Self.tiny

        await model.beginDeletingModel(Self.tiny, in: store)?.value
        await model.awaitModelListRefresh()
        model.applyModelScan(store.scan())

        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(model.settings.selectedModel != Self.tiny)
        #expect(ModelCatalog.shippedVariant(id: model.settings.selectedModel) != nil)
        #expect(model.settings.dictationModelRaw.isEmpty)
        #expect(model.settings.liveTextModelRaw.isEmpty)
    }

    @Test("the better model is suggested to Apple Speech alone, until it is declined")
    func offerRules() async {
        let defaults = temporaryDefaults()
        let download = ModelDownload(defaults: defaults, offeredID: Self.better)
        #expect(download.offer(selected: Self.apple, downloaded: []) == Self.better)
        #expect(download.offer(selected: Self.tiny, downloaded: []) == nil)
        #expect(download.offer(selected: Self.apple, downloaded: [Self.tiny]) == nil)

        download.start(Self.better, replacing: Self.apple) { _ in try await Task.sleep(for: .seconds(60)) } ended: { _ in }
        await waitUntil { download.lane.current != nil }
        #expect(download.offer(selected: Self.apple, downloaded: []) == nil)
        download.cancel(Self.better)
        await download.settled(Self.better)
        download.declineOffer()
        #expect(download.offer(selected: Self.apple, downloaded: []) == nil)
        #expect(ModelDownload(defaults: defaults, offeredID: Self.better).offer(selected: Self.apple, downloaded: []) == nil)
    }

    @Test("a small Mac is offered the light model only when it speaks the person's languages, and a barred one nothing")
    func offerFitsTheMac() {
        let open = ManagedConfiguration(plistOverride: [:])
        #expect(ModelDownload.offer(managed: open, memory: 16 << 30, languages: ["it"]) == Self.better)
        #expect(ModelDownload.offer(managed: open, memory: 8 << 30, languages: ["it", "en"]) == ModelCatalog.ultraID)
        #expect(ModelDownload.offer(managed: open, memory: 8 << 30, languages: ["it", "ja"]) == Self.better)
        #expect(ModelDownload.offer(managed: ManagedConfiguration(plistOverride: ["disableModelDownloads": true])) == nil)
    }
}

@MainActor
@Suite("Download lane")
struct DownloadLaneTests {
    /// Work that goes on from what it left, as a real download does, and waits at each step for the test.
    private final class Steps: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (done: 0, starts: [Int](), allowed: 0))
        var starts: [Int] { state.withLock { $0.starts } }
        func allow(_ steps: Int) { state.withLock { $0.allowed = steps } }

        func run(_ progress: @Sendable (Double) -> Void) async throws {
            state.withLock { $0.starts.append($0.done) }
            while state.withLock({ $0.done }) < 10 {
                try Task.checkCancellation()
                let stepped = state.withLock { state -> Int? in
                    guard state.done < state.allowed else { return nil }
                    state.done += 1
                    return state.done
                }
                if let stepped { progress(Double(stepped) / 10) } else { try await Task.sleep(for: .milliseconds(2)) }
            }
        }
    }

    @Test("one comes down at a time in the order asked for, and a paused one gives up its place and goes on from where it was")
    func oneAtATimeAndPause() async throws {
        let lane = DownloadLane(defaults: temporaryDefaults()) { _ in true }
        let first = Steps(), second = Steps()
        let one = Task { try await lane.run("one", title: "One", bytes: 100) { try await first.run($0) } }
        await waitUntil { lane.download("one")?.state == .running }
        let two = Task { try await lane.run("two", title: "Two", bytes: 100) { try await second.run($0) } }
        await waitUntil { lane.download("two")?.state == .waiting }

        first.allow(4)
        await waitUntil { lane.download("one")?.fraction == 0.4 }
        lane.pause("one")
        await waitUntil { lane.download("two")?.state == .running }
        #expect(lane.download("one")?.state == .paused)
        #expect(lane.download("one")?.fraction == 0.4)

        lane.resume("one")
        #expect(lane.download("one")?.state == .waiting)
        first.allow(10)
        second.allow(10)
        try await two.value
        try await one.value
        #expect(first.starts == [0, 4])
        #expect(second.starts == [0])
        #expect(lane.downloads.isEmpty)
    }

    @Test("a connection that goes is waited for and the download goes on; one that brings nothing five times over ends it")
    func waitsForTheConnection() async throws {
        let lane = DownloadLane(defaults: temporaryDefaults()) { _ in false }
        let tries = OSAllocatedUnfairLock(initialState: 0)
        try await lane.run("one", title: "One", bytes: 100) { _ in
            let count = tries.withLock { $0 += 1; return $0 }
            if count < 3 { throw URLError(.notConnectedToInternet) }
        }
        #expect(tries.withLock { $0 } == 3)

        tries.withLock { $0 = 0 }
        await #expect(throws: URLError.self) {
            try await lane.run("two", title: "Two", bytes: 100) { _ in
                tries.withLock { $0 += 1 }
                throw URLError(.timedOut)
            }
        }
        #expect(tries.withLock { $0 } == DownloadLane.fruitlessTries + 1)
        #expect(lane.downloads.isEmpty)
    }

    @Test("a cancel ends one that runs, one that waits its turn and one that waits for the connection")
    func cancelEndsEveryState() async {
        let lane = DownloadLane(defaults: temporaryDefaults()) { _ in
            try? await Task.sleep(for: .seconds(60))
            return true
        }
        let offline = Task { try await lane.run("offline", title: "", bytes: 1) { _ in throw URLError(.networkConnectionLost) } }
        await waitUntil { lane.download("offline")?.state == .offline }
        let waiting = Task { try await lane.run("waiting", title: "", bytes: 1) { _ in } }
        await waitUntil { lane.download("waiting") != nil }
        lane.cancel("waiting")
        await #expect(throws: CancellationError.self) { try await waiting.value }
        lane.cancel("offline")
        await #expect(throws: CancellationError.self) { try await offline.value }
        let running = Task { try await lane.run("running", title: "", bytes: 1) { _ in try await Task.sleep(for: .seconds(60)) } }
        await waitUntil { lane.download("running")?.state == .running }
        running.cancel()
        await #expect(throws: CancellationError.self) { try await running.value }
        #expect(lane.downloads.isEmpty)
    }

    @Test("a quit remembers what was coming down and not what was paused")
    func rememberedAcrossAQuit() async {
        let defaults = temporaryDefaults()
        let lane = DownloadLane(defaults: defaults) { _ in true }
        for id in ["one", "two"] {
            Task { try? await lane.run(id, title: id, bytes: 1) { _ in try await Task.sleep(for: .seconds(60)) } }
            await waitUntil { lane.download(id) != nil }
        }
        lane.pause("one")
        await waitUntil { lane.download("two")?.state == .running }

        #expect(DownloadLane(defaults: defaults).unfinishedAtQuit == ["two"])
        lane.cancel("one")
        lane.cancel("two")
        await waitUntil { lane.downloads.isEmpty }
        #expect(DownloadLane(defaults: defaults).unfinishedAtQuit.isEmpty)
    }
}
