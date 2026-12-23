import Foundation
import Testing
import os
import ParolaCore
import ParolaTestSupport
@testable import ParolaSpeech

@Suite("VoiceStore")
struct VoiceStoreTests {
    private final class Recorder: Sendable {
        private let events = OSAllocatedUnfairLock<[String]>(initialState: [])
        var all: [String] { events.withLock { $0 } }
        func add(_ event: String) { events.withLock { $0.append(event) } }
    }

    private struct Rig {
        let directory: URL
        let modelStore: ModelStore
        let store: VoiceStore
        let recorder: Recorder
    }

    private enum Outcome {
        case complete
        case fail(any Error)
        case leaveInterrupted(any Error)
        case wait(TestSignal)
    }

    private func rig(
        managed: [String: Any] = [:],
        acknowledged: Bool = true,
        freeSpace: Int64? = nil,
        outcome: @escaping @Sendable (VoiceDownloadPart) -> Outcome = { _ in .complete }
    ) -> Rig {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-store-\(UUID().uuidString)", isDirectory: true)
        let defaults = temporaryDefaults("parola-voice-store-")
        defaults.set(managed, forKey: "com.apple.configuration.managed")
        let modelStore = ModelStore(
            modelsDirectory: directory, defaults: defaults,
            managedConfiguration: ManagedConfiguration(storage: defaults)
        )
        let recorder = Recorder()
        let store = VoiceStore(
            modelStore: modelStore,
            isLicenceAcknowledged: { _ in acknowledged },
            evict: { recorder.add("evict \($0)") },
            download: { part, destination, progress in
                recorder.add("download \(part.installDirectory) -> \(destination.path.replacingOccurrences(of: directory.path, with: ""))")
                switch outcome(part) {
                case .complete:
                    progress(0.5)
                    try Self.install(part, at: destination)
                    progress(1)
                case .fail(let error):
                    throw error
                case .leaveInterrupted(let error):
                    try Self.writeSidecar(at: destination)
                    throw error
                case .wait(let signal):
                    await signal.wait("the test to release the download")
                    try Self.install(part, at: destination)
                }
            },
            freeSpace: { _ in freeSpace }
        )
        return Rig(directory: directory, modelStore: modelStore, store: store, recorder: recorder)
    }

    private static func install(_ part: VoiceDownloadPart, at destination: URL, revision: String? = nil) throws {
        let fm = FileManager.default
        for entry in part.include {
            let file = entry.hasSuffix("/")
                ? destination.appendingPathComponent(entry).appendingPathComponent("weights.bin")
                : destination.appendingPathComponent(entry)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
        try Data((revision ?? part.revision).utf8).write(to: destination.appendingPathComponent(".parola-revision"))
    }

    private static func writeSidecar(at destination: URL) throws {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: destination.appendingPathComponent(HuggingFaceDownloader.sidecarFilename))
    }

    private let pocket = VoiceCatalog.pocketPacks[0]
    private let supertonic = VoiceCatalog.supertonic

    @Test("a finished download reads as installed, and a Pocket pack lands under Models/pocket-tts")
    func installs() async throws {
        let rig = rig()
        #expect(!rig.store.isInstalled(pocket))
        let progress = OSAllocatedUnfairLock<[Double]>(initialState: [])
        try await rig.store.download(pocket) { value in progress.withLock { $0.append(value) } }
        #expect(rig.store.isInstalled(pocket))
        #expect(rig.store.installedPacks().map(\.id).contains("pocket-tts-italian"))
        #expect(rig.recorder.all == ["download FluidInference/pocket-tts-italian -> /voices/FluidInference/pocket-tts-italian/Models/pocket-tts"])
        #expect(progress.withLock { $0 }.last == 1)
        #expect(rig.store.sizeOnDisk(pocket) > 0)
    }

    @Test("an installed pack is not downloaded again, even with downloads disabled by policy")
    func installedNeedsNoDownload() async throws {
        let open = rig()
        try await open.store.download(pocket)
        try await open.store.download(pocket)
        #expect(open.recorder.all.count == 1)

        let managed = rig(managed: ["disableModelDownloads": true])
        try Self.install(pocket.parts[0], at: managed.store.contentURL(of: pocket.parts[0]))
        try await managed.store.download(pocket)
        #expect(managed.recorder.all.isEmpty)
    }

    @Test("a policy that disables downloads refuses before any request")
    func policyRefusal() async {
        let rig = rig(managed: ["disableModelDownloads": true])
        await #expect(throws: ParolaError.self) { try await rig.store.download(pocket) }
        #expect(rig.recorder.all.isEmpty)
    }

    @Test("Supertonic waits for the licence to be accepted; Pocket doesn't")
    func licenceRefusal() async throws {
        let refused = rig(acknowledged: false)
        await #expect(throws: VoiceStore.Failure.licenceNotAcknowledged(pack: "supertonic-3")) {
            try await refused.store.download(supertonic)
        }
        #expect(refused.recorder.all.isEmpty)
        try await refused.store.download(pocket)
        #expect(refused.store.isInstalled(pocket))

        let accepted = rig(acknowledged: true)
        try await accepted.store.download(supertonic)
        #expect(accepted.store.isInstalled(supertonic))
    }

    @Test("less free space than the size plus 10 percent refuses before any request")
    func spaceRefusal() async {
        let needed = pocket.sizeBytes + pocket.sizeBytes / 10
        let tight = rig(freeSpace: needed - 1)
        await #expect(throws: VoiceStore.Failure.notEnoughSpace(needed: needed, available: needed - 1)) {
            try await tight.store.download(pocket)
        }
        #expect(tight.recorder.all.isEmpty)
    }

    @Test("a failed download is one typed error and leaves nothing installed; a cancelled one stays a cancellation")
    func failuresAndCancel() async throws {
        let failing = rig(outcome: { _ in .leaveInterrupted(URLError(.notConnectedToInternet)) })
        do {
            try await failing.store.download(pocket)
            Issue.record("expected a failure")
        } catch let error as VoiceStore.Failure {
            if case .downloadFailed(let id, _) = error {
                #expect(id == "pocket-tts-italian")
            } else {
                Issue.record("wrong failure \(error)")
            }
        }
        #expect(!failing.store.isInstalled(pocket))

        let cancelled = rig(outcome: { _ in .leaveInterrupted(CancellationError()) })
        await #expect(throws: CancellationError.self) { try await cancelled.store.download(pocket) }
        #expect(!cancelled.store.isInstalled(pocket))

        let urlCancelled = rig(outcome: { _ in .fail(URLError(.cancelled)) })
        await #expect(throws: CancellationError.self) { try await urlCancelled.store.download(pocket) }
    }

    @Test("a pack left unfinished says how much of it is here, and a delete gives all of it back")
    func unfinishedPackIsListed() async throws {
        let rig = rig()
        #expect(rig.store.incomplete(pocket) == nil)
        let part = pocket.parts[0], folder = rig.store.contentURL(of: part), parts = folder.appendingPathComponent(".parola-parts")
        try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        try DownloadSidecar(repo: part.repo, revision: part.revision, files: [:])
            .write(to: folder.appendingPathComponent(HuggingFaceDownloader.sidecarFilename))
        try Data(repeating: 1, count: 5_000).write(to: parts.appendingPathComponent("one"))
        #expect(rig.store.incomplete(pocket)?.reason == .interrupted)
        #expect(rig.store.incomplete(pocket)?.heldBytes ?? 0 >= 5_000)

        try await rig.store.delete(pocket)
        #expect(rig.store.incomplete(pocket) == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(!rig.store.isInstalled(pocket))
    }

    @Test("a wrong revision, a missing file or a left-over sidecar reads as not installed")
    func installedChecks() throws {
        let rig = rig()
        let part = pocket.parts[0]
        let content = rig.store.contentURL(of: part)

        try Self.install(part, at: content, revision: String(repeating: "a", count: 40))
        #expect(!rig.store.isInstalled(pocket))

        try Self.install(part, at: content)
        #expect(rig.store.isInstalled(pocket))

        try FileManager.default.removeItem(at: content.appendingPathComponent(part.include.last!))
        #expect(!rig.store.isInstalled(pocket))

        try Self.install(part, at: content)
        try Self.writeSidecar(at: content)
        #expect(!rig.store.isInstalled(pocket))
    }

    @Test("a pin bump evicts the engine, downloads at the new pin, and clears what only the old pin named once the new set is complete, keeping unknown files")
    func pinChange() async throws {
        let stragglerDuringDownload = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let stragglerSeen = OSAllocatedUnfairLock(initialState: false)
        let rig = rig(outcome: { _ in
            if let straggler = stragglerDuringDownload.withLock({ $0 }) {
                stragglerSeen.withLock { $0 = FileManager.default.fileExists(atPath: straggler.path) }
            }
            return .complete
        })
        let old = pocket.parts[0]
        let content = rig.store.contentURL(of: old)
        try Self.install(old, at: content)
        let straggler = content.appendingPathComponent("v2.1/italian/dropped.bin")
        try Data("old".utf8).write(to: straggler)
        stragglerDuringDownload.withLock { $0 = straggler }
        let unknown = content.appendingPathComponent("v2.1/italian/mine.bin")
        try Data("mine".utf8).write(to: unknown)

        let bumped = VoicePack(
            id: pocket.id, engine: pocket.engine, displayName: pocket.displayName, sizeBytes: pocket.sizeBytes,
            parts: [VoiceDownloadPart(
                repo: old.repo, revision: String(repeating: "b", count: 40), include: old.include,
                installDirectory: old.installDirectory, contentSubdirectory: old.contentSubdirectory, sizeBytes: old.sizeBytes,
                supersededInclude: ["v2.1/italian/dropped.bin"]
            )],
            voicesByLanguage: pocket.voicesByLanguage, licence: pocket.licence, supersededInstallDirectories: []
        )
        #expect(!rig.store.isInstalled(bumped))
        try await rig.store.download(bumped)
        #expect(rig.recorder.all.first == "evict pocket-tts-italian")
        #expect(stragglerSeen.withLock { $0 })
        #expect(!FileManager.default.fileExists(atPath: straggler.path))
        #expect(FileManager.default.fileExists(atPath: unknown.path))
        #expect(rig.store.isInstalled(bumped))
    }

    @Test("an earlier pin's path that the new pin still reads, holds or sits inside is never removed")
    func supersededGuard() async throws {
        let rig = rig()
        let base = pocket.parts[0]
        let root = "v2.1/italian/"
        let part = VoiceDownloadPart(
            repo: base.repo, revision: String(repeating: "c", count: 40),
            include: [root + "cond_prefill.mlmodelc/", root + "constants_bin/tokenizer.model"],
            installDirectory: base.installDirectory, contentSubdirectory: base.contentSubdirectory, sizeBytes: base.sizeBytes,
            supersededInclude: [
                root + "cond_prefill.mlmodelc/",
                root + "cond_prefill.mlmodelc/weights.bin",
                root + "constants_bin/",
                root + "constants_bin/tokenizer.model",
                root + "old_step.mlmodelc/",
            ]
        )
        let pack = VoicePack(
            id: pocket.id, engine: pocket.engine, displayName: pocket.displayName, sizeBytes: pocket.sizeBytes,
            parts: [part], voicesByLanguage: pocket.voicesByLanguage, licence: pocket.licence, supersededInstallDirectories: []
        )
        let content = rig.store.contentURL(of: part)
        let old = content.appendingPathComponent(root + "old_step.mlmodelc/weights.bin")
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old)

        try await rig.store.download(pack)

        let kept = [root + "cond_prefill.mlmodelc/weights.bin", root + "constants_bin/tokenizer.model"]
        let lost = kept.filter { !FileManager.default.fileExists(atPath: content.appendingPathComponent($0).path) }
        #expect(lost.isEmpty, Comment(rawValue: lost.joined(separator: ", ")))
        #expect(!FileManager.default.fileExists(atPath: content.appendingPathComponent(root + "old_step.mlmodelc").path))
        #expect(rig.store.isInstalled(pack))
    }

    @Test("delete evicts the engine first, then removes only that pack")
    func deleteEvictsFirst() async throws {
        let rig = rig()
        try await rig.store.download(pocket)
        try await rig.store.download(VoiceCatalog.pocketPacks[1])
        try await rig.store.delete(pocket)
        #expect(rig.recorder.all.suffix(1) == ["evict pocket-tts-italian"])
        #expect(!rig.store.isInstalled(pocket))
        #expect(rig.store.isInstalled(VoiceCatalog.pocketPacks[1]))
        #expect(!FileManager.default.fileExists(atPath: rig.store.installURL(of: pocket.parts[0]).path))
    }

    @Test("two requests for one pack download it once")
    func serialized() async throws {
        let release = TestSignal()
        let rig = rig(outcome: { _ in .wait(release) })
        let first = GuardedTask { try await rig.store.download(pocket) }
        let second = GuardedTask { try await rig.store.download(pocket) }
        for _ in 0..<50 { await Task.yield() }
        release.fire()
        _ = try await first.value("the first download")
        _ = try await second.value("the second download")
        #expect(rig.recorder.all.filter { $0.hasPrefix("download") }.count == 1)
    }

    @Test("ModelStore's orphan scan never lists the voices folder")
    func orphanScanIgnoresVoices() async throws {
        let rig = rig()
        try await rig.store.download(supertonic)
        let listed = try rig.modelStore.installedModels().map(\.name)
        #expect(!listed.contains { $0.contains("supertonic") || $0.contains("pocket") }, Comment(rawValue: "\(listed)"))
        #expect(rig.store.root.deletingLastPathComponent() == rig.modelStore.directory)
    }

    @Test("a superseded folder is listed unless a live install overlaps it")
    func superseded() throws {
        let rig = rig()
        let live = pocket.parts[0]
        let pack = VoicePack(
            id: pocket.id, engine: .pocket, displayName: "x", sizeBytes: 1, parts: [live],
            voicesByLanguage: [:], licence: nil,
            supersededInstallDirectories: ["FluidInference/pocket-tts-italian-v1", live.installDirectory]
        )
        for directory in pack.supersededInstallDirectories {
            try FileManager.default.createDirectory(
                at: rig.store.root.appendingPathComponent(directory), withIntermediateDirectories: true
            )
        }
        #expect(rig.store.supersededFolders(in: [pack]).map(\.lastPathComponent) == ["pocket-tts-italian-v1"])
    }
}
