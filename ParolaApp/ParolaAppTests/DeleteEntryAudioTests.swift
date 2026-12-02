import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Deleting an entry's audio", .serialized)
struct DeleteEntryAudioTests {

    private func makeModel(_ label: String) -> AppModel {
        let model = AppModel(
            skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("na-\(label)"),
            features: Set(ParolaFeature.allCases)
        )
        model.completionSoundPlayer = {}
        model.playSoundWhenFinished = false
        model.cardMetadataOperation = { _ in CardMetadata(title: "Titled", summary: "Summed up.") }
        model.sweptFolders = { [] }
        return model
    }

    private func makeAudio() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-na-\(UUID().uuidString).m4a")
        try Data(repeating: 7, count: 4096).write(to: url)
        return url
    }

    private func transcribed(_ text: String = "kept words") -> Transcript {
        Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: text)], language: "en", modelName: "stub")
    }

    private func seed(_ model: AppModel, _ transcript: Transcript, audio: URL?) async throws -> LibraryEntry {
        let entry = try await model.library.add(transcript: transcript, audioSource: audio)
        await model.refreshLibraryAndWait()
        return entry
    }

    private func audioFiles(in entry: LibraryEntry) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: entry.bundleURL.path)) ?? []).filter { $0.hasPrefix("audio.") }
    }

    @Test("Delete Audio asks once, then the open transcript keeps its text, loses its player and says why")
    func deleteFromTheOpenTranscript() async throws {
        let model = makeModel("open")
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await seed(model, transcribed(), audio: audio)
        _ = try await model.openEntry(entry.id)
        #expect(model.player != nil)
        #expect(model.canDeleteSelectedEntryAudio)

        model.askToDeleteAudio(of: entry.id)
        #expect(model.pendingAudioDeletion?.entryID == entry.id)
        #expect(audioFiles(in: entry) == ["audio.m4a"], "nothing goes before the alert is answered")
        model.confirmDeleteAudio()
        await waitUntil { model.selectedEntryAudioDeletedAt != nil }

        let deleted = try #require(model.selectedEntryAudioDeletedAt)
        #expect(audioFiles(in: entry).isEmpty)
        #expect(model.transcript?.text == "kept words")
        #expect(model.player == nil)
        #expect(model.sourceFileURL == nil)
        #expect(model.libraryBundleSizes[entry.id] == 0)
        #expect(!model.canTranscribeAgain)
        #expect(!model.canDetectSpeakersAgain)
        #expect(!model.selectedEntryHasStoredAudio)
        #expect(model.retranscribeUnavailableReason == AppModel.audioDeletedNote(on: deleted))
        #expect(model.audioDeletionBlocker(for: entry.id) == AppModel.audioDeletedNote(on: deleted))
    }

    @Test("an entry a run still uses, a take never transcribed, or a run that heard no words keeps its audio and says why")
    func busyOrWordlessKeepsAudio() async throws {
        let model = makeModel("busy")
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let busy = try await seed(model, transcribed(), audio: audio)
        let untranscribed = try await seed(model, Transcript(segments: [], language: "", modelName: ""), audio: audio)
        let heardNothing = try await seed(model, Transcript(segments: [], language: "en", modelName: "stub"), audio: audio)
        let wordless = "This recording has no transcribed words yet, so its audio is all it holds."
        let busyReason = "Parola is still working on this recording. Try again when it finishes."

        model.retranscribeRequest = RetranscribeRequest(entryID: busy.id, modelName: "stub", language: nil)
        #expect(model.audioDeletionBlocker(for: busy.id) == busyReason)
        model.retranscribeRequest = nil
        model.beginLandingSteps(of: busy.id)
        #expect(model.audioDeletionBlocker(for: busy.id) == busyReason)
        let refused = await model.deleteAudio(of: busy.id)

        #expect(!refused)
        #expect(model.nonFatalWarning == busyReason)
        #expect(audioFiles(in: busy) == ["audio.m4a"])
        #expect(!model.canDeleteAudio(of: untranscribed.id))
        #expect(model.audioDeletionBlocker(for: untranscribed.id) == wordless)
        #expect(model.audioDeletionBlocker(for: heardNothing.id) == wordless)
        #expect(!(await model.deleteAudio(of: untranscribed.id)))
        #expect(!(await model.deleteAudio(of: heardNothing.id)))
        #expect(audioFiles(in: untranscribed) == ["audio.m4a"])
        #expect(audioFiles(in: heardNothing) == ["audio.m4a"])
    }

    @Test("two landings of one entry keep it busy until both have finished their steps")
    func overlappingLandingsKeepTheEntryBusy() async throws {
        let model = makeModel("overlap")
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await seed(model, transcribed(), audio: audio)

        model.beginLandingSteps(of: entry.id)
        model.beginLandingSteps(of: entry.id)
        model.endLandingSteps(of: entry.id)
        let busyWhileOneRuns = !model.canDeleteAudio(of: entry.id)
        model.endLandingSteps(of: entry.id)

        #expect(busyWhileOneRuns)
        #expect(model.canDeleteAudio(of: entry.id))
    }

    @Test("a mic track on its way into the entry keeps the entry busy until its record is set")
    func micTrackOnItsWayKeepsTheEntryBusy() async throws {
        let model = makeModel("mic")
        let audio = try makeAudio()
        let mic = try makeAudio()
        defer {
            try? FileManager.default.removeItem(at: audio)
            try? FileManager.default.removeItem(at: mic)
        }
        let entry = try await seed(model, transcribed(), audio: audio)
        let gate = MicTrackGate()
        model.beforeMicTrackRecorded = { await gate.hold() }

        let keeping = Task { await model.keepMicTrack(StoppedMicTrack(file: mic, offset: 0), forEntry: entry.id) }
        await waitUntil { gate.isHolding }
        let busyOnTheWay = !model.canDeleteAudio(of: entry.id)
        gate.release()
        _ = await keeping.value

        #expect(busyOnTheWay)
        #expect(model.micTrackRecords[entry.id] != nil)
        #expect(!model.canDeleteAudio(of: entry.id))
    }

    @Test("an edit not yet saved is saved before the audio goes")
    func pendingEditIsSavedFirst() async throws {
        let model = makeModel("edit")
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await seed(model, transcribed(), audio: audio)
        _ = try await model.openEntry(entry.id)
        model.editSegment(id: 0, newText: "edited words")
        #expect(model.hasTranscriptWriteOutstanding)

        let deleted = await model.deleteAudio(of: entry.id)

        #expect(deleted)
        let stored = try ParolaDocument.read(at: entry.bundleURL)
        #expect(stored.transcript.text == "edited words")
        #expect(stored.manifest.audioDeletedAt != nil)
    }

    @Test("an edit that can't be saved keeps the audio")
    func failedSaveKeepsAudio() async throws {
        let model = makeModel("failed-save")
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await seed(model, transcribed(), audio: audio)
        _ = try await model.openEntry(entry.id)
        model.editSegment(id: 0, newText: "edited words")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: entry.bundleURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.bundleURL.path) }

        let deleted = await model.deleteAudio(of: entry.id)

        #expect(!deleted)
        #expect(model.nonFatalWarning == "Parola couldn't save your last change, so the audio was kept.")
        #expect(audioFiles(in: entry) == ["audio.m4a"])
        #expect(model.selectedEntryAudioDeletedAt == nil)
    }

    @Test("the bridge deletes through the same checks, refuses with the menu's reason, and lists when the audio went")
    func bridgeDeletesThroughTheSameChecks() async throws {
        let model = makeModel("bridge")
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await seed(model, transcribed(), audio: audio)
        let textOnly = try await seed(model, transcribed(), audio: nil)
        let server = try ParolaAutomationServer(model: model)
        let context = AutomationContext(model: model, server: server)
        let commands = Dictionary(uniqueKeysWithValues: server.libraryCommands().map { ($0.name, $0) })
        let delete = try #require(commands["deleteEntryAudio"])
        let list = try #require(commands["listEntries"])

        var refusal: String?
        do {
            _ = try await delete.handler(try delete.validate(AutomationArgs(["id": .string(textOnly.id)])), context)
        } catch AutomationError.precondition(let reason) {
            refusal = reason
        }
        let deleted = try await delete.handler(try delete.validate(AutomationArgs(["id": .string(entry.id)])), context)
        let listed = try await list.handler(try list.validate(AutomationArgs()), context)
        withExtendedLifetime(server) {}

        #expect(refusal == "This transcript came in without its audio.")
        guard case .object(let reply) = deleted, case .array(let rows) = listed else {
            Issue.record("deleteEntryAudio and listEntries answer with an object and an array")
            return
        }
        let stamp = try #require(model.libraryEntry(id: entry.id)?.audioDeletedAt)
        #expect(reply["audioDeletedAt"] == .double(stamp.timeIntervalSince1970))
        let row = rows.compactMap { row -> [String: AutomationValue]? in
            guard case .object(let fields) = row, fields["id"] == .string(entry.id) else { return nil }
            return fields
        }.first
        #expect(row?["audioDeletedAt"] == .double(stamp.timeIntervalSince1970))
        #expect(audioFiles(in: entry).isEmpty)
    }

    @Test("an entry whose audio was deleted auto-exports a document that opens without audio and says when it went")
    func documentOfAnEntryWithoutAudioOpens() async throws {
        let model = makeModel("document")
        let exports = FileManager.default.temporaryDirectory.appendingPathComponent("parola-na-doc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: exports) }
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        model.autoExportDocument = true
        #expect(model.setAutoExportFolder(exports))
        let seeded = try await seed(model, transcribed(), audio: audio)
        #expect(await model.deleteAudio(of: seeded.id))
        let entry = try #require(model.libraryEntry(id: seeded.id))

        await model.exportDocument(of: entry)?.value

        let documents = try FileManager.default.contentsOfDirectory(atPath: exports.path).filter { $0.hasSuffix(".parola") }
        let written = try #require(documents.first)
        let document = try ParolaDocument.read(at: exports.appendingPathComponent(written))
        #expect(document.audioURL == nil)
        #expect(document.transcript.text == "kept words")
        #expect(document.manifest.audioDeletedAt == entry.audioDeletedAt)
    }
}

@MainActor
private final class MicTrackGate {
    private(set) var isHolding = false
    private var waiter: CheckedContinuation<Void, Never>?

    func hold() async {
        isHolding = true
        await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        waiter?.resume()
        waiter = nil
    }
}
