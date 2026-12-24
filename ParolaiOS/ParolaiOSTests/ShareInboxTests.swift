import Foundation
import Testing
@testable import Parola
import ParolaCore

@Suite("Share inbox import")
@MainActor
struct ShareInboxTests {
    private struct Rig {
        let root: URL
        let inbox: URL
        let library: LibraryStore
        let coordinator: TranscriptionCoordinator
        let importer: ShareInboxImporter
    }

    private func makeRig(transcribe: @escaping @Sendable (URL, TranscriptionOptions, @escaping @Sendable (Double) -> Void) async throws -> Transcript = { _, _, _ in
        Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Words.")], language: "en", modelName: "base")
    }) throws -> Rig {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-share-tests-\(UUID().uuidString)", isDirectory: true)
        let inbox = root.appendingPathComponent("inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let library = LibraryStore(libraryURL: root.appendingPathComponent("library", isDirectory: true))
        let settings = UserSettings(defaults: temporaryDefaults())
        let coordinator = TranscriptionCoordinator(library: library, settings: settings)
        coordinator.transcribeFile = transcribe
        return Rig(
            root: root, inbox: inbox, library: library, coordinator: coordinator,
            importer: ShareInboxImporter(library: library, coordinator: coordinator)
        )
    }

    private func share(_ rig: Rig, samples: Int, name: String) throws -> ShareInboxItem {
        try ShareInbox.add(copying: TestAudio.writeWav(samples: samples, named: "\(UUID().uuidString)-\(name)"), named: name, root: rig.inbox)
    }

    @Test("Each shared file becomes one entry and its folder goes", .timeLimit(.minutes(1)))
    func oneEntryPerItem() async throws {
        let rig = try makeRig()
        let first = try share(rig, samples: 20_000, name: "Memo one.wav")
        let second = try share(rig, samples: 24_000, name: "Memo two.wav")

        await rig.importer.importPending(from: rig.inbox)

        let entries = await rig.library.list()
        #expect(Set(entries.map(\.title)) == ["Memo one", "Memo two"])
        #expect(!FileManager.default.fileExists(atPath: first.folder.path))
        #expect(!FileManager.default.fileExists(atPath: second.folder.path))
    }

    @Test("An item left behind by a crash after its entry was saved is dropped, not imported twice", .timeLimit(.minutes(1)))
    func idempotentAcrossCrash() async throws {
        let rig = try makeRig()
        let item = try share(rig, samples: 20_000, name: "Memo.wav")
        await rig.importer.importPending(from: rig.inbox)
        let again = try ShareInbox.add(copying: TestAudio.writeWav(samples: 20_000, named: "\(UUID().uuidString)-Memo.wav"), named: "Memo.wav", root: rig.inbox)
        #expect(await rig.library.list().count == 1)

        await rig.importer.importPending(from: rig.inbox)

        #expect(await rig.library.list().count == 1)
        #expect(!FileManager.default.fileExists(atPath: again.folder.path))
        #expect(!FileManager.default.fileExists(atPath: item.folder.path))
    }

    @Test("A shared file the person stops stays in the library, and the next one runs", .timeLimit(.minutes(1)))
    func stoppedFileIsKept() async throws {
        let rig = try makeRig(transcribe: { audio, _, _ in
            if audio.lastPathComponent.contains("one") { try await Task.sleep(for: .seconds(600)) }
            return Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Words.")], language: "en", modelName: "base")
        })
        _ = try share(rig, samples: 20_000, name: "Memo one.wav")
        _ = try share(rig, samples: 24_000, name: "Memo two.wav")

        let imports = Task { await rig.importer.importPending(from: rig.inbox) }
        try await pollUntil { rig.coordinator.phase.isBusy && rig.coordinator.runName == "Memo one" }
        rig.coordinator.cancelFileTranscription()
        await imports.value

        let entries = await rig.library.list()
        #expect(entries.first { $0.title == "Memo one" }?.modelName == "")
        #expect(entries.first { $0.title == "Memo two" }?.modelName == "base")
        #expect(ShareInbox.pending(root: rig.inbox).isEmpty)
    }

    @Test("A file that fails twice lands as an untranscribed entry and leaves the Inbox", .timeLimit(.minutes(1)))
    func failureLandsAfterTwoAttempts() async throws {
        let rig = try makeRig(transcribe: { _, _, _ in throw ParolaError.captureUnavailable("boom") })
        let item = try share(rig, samples: 20_000, name: "Memo.wav")

        await rig.importer.importPending(from: rig.inbox)
        #expect(FileManager.default.fileExists(atPath: item.audio.path))
        #expect(await rig.library.list().isEmpty)
        await rig.importer.importPending(from: rig.inbox)

        #expect(!FileManager.default.fileExists(atPath: item.folder.path))
        let entries = await rig.library.list()
        #expect(entries.count == 1)
        let loaded = try await rig.library.load(try #require(entries.first).id)
        #expect(loaded.document.transcript.segments.isEmpty)
        #expect(loaded.document.audioURL != nil)
    }

    @Test("An item that crashed the app twice is never run again, it lands untranscribed", .timeLimit(.minutes(1)))
    func crashedAttemptsAreCounted() async throws {
        let ran = Counter()
        let rig = try makeRig(transcribe: { _, _, _ in
            ran.bump()
            throw CancellationError()
        })
        var item = try share(rig, samples: 20_000, name: "Lecture.wav")
        item = try #require(ShareInbox.beginAttempt(item))
        item = try #require(ShareInbox.beginAttempt(item))
        #expect(ShareInbox.pending(root: rig.inbox).first?.info.attempts == 2)

        await rig.importer.importPending(from: rig.inbox)

        #expect(ran.count == 0)
        #expect(ShareInbox.pending(root: rig.inbox).isEmpty)
        #expect(await rig.library.list().count == 1)
    }

    @Test("A file that ends the app while it is hashed is given up without being read again", .timeLimit(.minutes(1)))
    func hashingCountsAsAnAttempt() async throws {
        let rig = try makeRig()
        _ = try share(rig, samples: 20_000, name: "Film.wav")
        let inbox = rig.inbox
        let hashed = Counter()
        let counted = Counter()
        rig.importer.digest = { _ in
            hashed.bump()
            if ShareInbox.pending(root: inbox).first?.info.attempts == 1 { counted.bump() }
            return nil
        }
        await rig.importer.importPending(from: inbox)
        #expect(hashed.count == 1 && counted.count == 1)

        var crashed = try share(rig, samples: 24_000, name: "Longer film.wav")
        crashed = try #require(ShareInbox.beginAttempt(crashed))
        _ = try #require(ShareInbox.beginAttempt(crashed))
        await rig.importer.importPending(from: inbox)

        #expect(hashed.count == 1)
        #expect(ShareInbox.pending(root: inbox).isEmpty)
        let entry = try #require(await rig.library.list().first { $0.title == "Longer film" })
        #expect(entry.sourceDigest == "")
    }

    @Test("A download that fails does not count against the item", .timeLimit(.minutes(1)))
    func transientFailureKeepsAttempts() async throws {
        let rig = try makeRig(transcribe: { _, _, _ in throw URLError(.notConnectedToInternet) })
        let item = try share(rig, samples: 20_000, name: "Memo.wav")

        await rig.importer.importPending(from: rig.inbox)
        await rig.importer.importPending(from: rig.inbox)
        await rig.importer.importPending(from: rig.inbox)

        #expect(ShareInbox.pending(root: rig.inbox).first?.info.attempts == 0)
        #expect(FileManager.default.fileExists(atPath: item.audio.path))
        #expect(await rig.library.list().isEmpty)
    }

    @Test("An import cut off with the app goes to the Inbox, but not one that was still being copied")
    func interruptedImportIsQueuedAgain() throws {
        let rig = try makeRig()
        let temporary = rig.root.appendingPathComponent("tmp", isDirectory: true)
        let whole = temporary.appendingPathComponent("parola-import-\(UUID().uuidString)", isDirectory: true)
        let cutShort = temporary.appendingPathComponent("parola-import-\(UUID().uuidString)", isDirectory: true)
        _ = try TestAudio.writeWav(samples: 100, named: "Interview.wav", in: whole)
        _ = try TestAudio.writeWav(samples: 100, named: "Lecture.wav.partial", in: cutShort)

        TranscriptionCoordinator.requeueImportCopies(from: temporary, into: rig.inbox)

        #expect(ShareInbox.pending(root: rig.inbox).map(\.audio.lastPathComponent) == ["Interview.wav"])
        #expect(!FileManager.default.fileExists(atPath: whole.path))
        #expect(!FileManager.default.fileExists(atPath: cutShort.path))
    }

    @Test("A half-copied item is never listed", .timeLimit(.minutes(1)))
    func stagingIsInvisible() throws {
        let rig = try makeRig()
        let staging = rig.inbox.appendingPathComponent(UUID().uuidString + ShareInbox.stagingSuffix, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: staging.appendingPathComponent("Memo.wav"))

        #expect(ShareInbox.pending(root: rig.inbox).isEmpty)
    }

    @Test("A folder with only its JSON is cleaned up", .timeLimit(.minutes(1)))
    func emptyFolderGoes() throws {
        let rig = try makeRig()
        let item = try share(rig, samples: 20_000, name: "Memo.wav")
        try FileManager.default.removeItem(at: item.audio)

        #expect(ShareInbox.pending(root: rig.inbox).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: item.folder.path))
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func bump() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}
