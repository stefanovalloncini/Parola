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
        model.settings.playSoundWhenFinished = false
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
        await waitUntil { model.selectedEntryAudioDeletedAt != nil && model.sourceFileURL == nil && model.player == nil }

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
        #expect(model.nonFatalWarningTitle == .audioNotDeleted)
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
        #expect(model.nonFatalWarningTitle == .audioNotDeleted)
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

    @Test("a selection asks once for the entries the single delete would take, with the space that frees and how many it skips")
    func selectionAsksOnceForTheEntriesThatQualify() async throws {
        let model = makeModel("bulk-ask")
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let first = try await seed(model, transcribed("first"), audio: audio)
        let textOnly = try await seed(model, transcribed("text only"), audio: nil)
        let second = try await seed(model, transcribed("second"), audio: audio)
        try Data(repeating: 1, count: 100).write(to: second.bundleURL.appendingPathComponent(LoudnessSidecar.fileName))
        let wordless = try await seed(model, Transcript(segments: [], language: "en", modelName: "stub"), audio: audio)
        let busy = try await seed(model, transcribed("busy"), audio: audio)
        model.beginLandingSteps(of: busy.id)

        await model.askToDeleteAudio(ofEntries: [first.id, textOnly.id, second.id, wordless.id, busy.id])

        let ask = try #require(model.pendingBulkAudioDeletion)
        #expect(ask.entryIDs == [first.id, second.id])
        #expect(ask.skipped == 3)
        #expect(ask.bytes == 4096 * 2 + 100)
        #expect(audioFiles(in: first) == ["audio.m4a"], "nothing goes before the alert is answered")
        #expect(LibrarySelectionAlerts.audioDeletionTitle(for: ask) == "Delete the audio of 2 transcripts?")
        let message = LibrarySelectionAlerts.audioDeletionMessage(for: ask)
        #expect(message.hasPrefix("This frees \(AppFormat.byteSize(Int64(8292))) of disk space. The audio files are deleted"), "\(message)")
        #expect(message.hasSuffix("\n\n3 transcripts will be skipped: they have no audio, or Parola still needs it."), "\(message)")
        let nothingSkipped = BulkAudioDeletionAsk(entryIDs: [first.id, second.id], bytes: 8292, skipped: 0)
        #expect(!LibrarySelectionAlerts.audioDeletionMessage(for: nothingSkipped).contains("skipped"))

        model.pendingBulkAudioDeletion = nil
        await model.askToDeleteAudio(ofEntries: [first.id])
        #expect(model.pendingAudioDeletion?.entryID == first.id, "one entry gets the single alert")
        #expect(model.pendingBulkAudioDeletion == nil)
    }

    @Test("the bridge asks for a selection as the row menu does, then Delete Audio deletes and reports in one notice")
    func bridgeAsksAndAnswersForASelection() async throws {
        let model = makeModel("bulk-bridge")
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let first = try await seed(model, transcribed("first"), audio: audio)
        let textOnly = try await seed(model, transcribed("text only"), audio: nil)
        let second = try await seed(model, transcribed("second"), audio: audio)
        let server = try ParolaAutomationServer(model: model)
        let context = AutomationContext(model: model, server: server)
        let commands = Dictionary(uniqueKeysWithValues: server.libraryCommands().map { ($0.name, $0) })
        func run(_ name: String, _ args: [String: AutomationValue]) async throws -> [String: AutomationValue] {
            let command = try #require(commands[name])
            guard case .object(let fields) = try await command.handler(try command.validate(AutomationArgs(args)), context) else {
                throw AutomationError.precondition("\(name) did not reply with an object")
            }
            return fields
        }

        let asked = try await run("askToDeleteEntriesAudio", ["ids": .array([.string(first.id), .string(textOnly.id), .string(second.id)])])
        guard case .object(let bulk)? = asked["bulk"] else { Issue.record("no bulk ask in \(asked)"); return }
        #expect(bulk["entryIDs"] == .array([.string(first.id), .string(second.id)]))
        #expect(bulk["skipped"] == .int(1))
        #expect(bulk["title"] == .string("Delete the audio of 2 transcripts?"))
        #expect(audioFiles(in: first) == ["audio.m4a"], "nothing goes before the alert is answered")

        let answered = try await run("answerBulkAudioDeletion", ["choice": .string("delete")])
        #expect(answered["answered"] == .bool(true))
        guard case .object(let notice)? = answered["notice"] else { Issue.record("no notice in \(answered)"); return }
        #expect(notice["message"] == .string("Deleted the audio of 2 transcripts"))
        #expect(audioFiles(in: first).isEmpty)
        #expect(audioFiles(in: second).isEmpty)

        let again = try await run("answerBulkAudioDeletion", ["choice": .string("delete")])
        #expect(again["answered"] == .bool(false))
        withExtendedLifetime(server) {}
    }

    @Test("a failure on one entry of a selection leaves the others deleted, and one notice counts both")
    func failureInTheMiddleLeavesTheRestDeleted() async throws {
        let model = makeModel("bulk-failure")
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let first = try await seed(model, transcribed("first"), audio: audio)
        let stuck = try await seed(model, transcribed("stuck"), audio: audio)
        let last = try await seed(model, transcribed("last"), audio: audio)
        let stuckTitle = LibraryEntryDisplay.listTitle(for: try #require(model.libraryEntry(id: stuck.id)), showsAITitle: model.settings.showAITitles)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stuck.bundleURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.bundleURL.path) }

        await model.deleteAudio(ofEntries: [first.id, stuck.id, last.id])

        #expect(audioFiles(in: first).isEmpty)
        #expect(audioFiles(in: stuck) == ["audio.m4a"])
        #expect(audioFiles(in: last).isEmpty)
        #expect(model.libraryEntry(id: last.id)?.audioDeletedAt != nil)
        let notice = try #require(model.exportNotice)
        #expect(notice.message == "Deleted the audio of 2 transcripts · 1 failed")
        #expect(notice.tone == .failure)
        #expect(notice.failures.map(\.name) == [stuckTitle])
        #expect(model.nonFatalWarning == nil, "one notice for the selection, no banner per entry")
    }

    @Test("Delete Audio for a selection is on when one of its entries can lose its audio, and dimmed when none can")
    func selectionItemIsOnWhenOneEntryQualifies() async throws {
        let model = makeModel("bulk-enabled")
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let seededReady = try await seed(model, transcribed(), audio: audio)
        let seededTextOnly = try await seed(model, transcribed(), audio: nil)
        let seededWordless = try await seed(model, Transcript(segments: [], language: "en", modelName: "stub"), audio: audio)
        let ready = try #require(model.libraryEntry(id: seededReady.id))
        let textOnly = try #require(model.libraryEntry(id: seededTextOnly.id))
        let wordless = try #require(model.libraryEntry(id: seededWordless.id))

        #expect(LibraryRowItem.deleteAudio.isEnabled(for: [textOnly, ready], model: model))
        #expect(!LibraryRowItem.deleteAudio.isEnabled(for: [textOnly, wordless], model: model))
        model.beginLandingSteps(of: ready.id)
        #expect(!LibraryRowItem.deleteAudio.isEnabled(for: [textOnly, ready], model: model))
    }

    @Test("an entry whose audio was deleted auto-exports a document that opens without audio and says when it went")
    func documentOfAnEntryWithoutAudioOpens() async throws {
        let model = makeModel("document")
        let exports = FileManager.default.temporaryDirectory.appendingPathComponent("parola-na-doc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: exports) }
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        model.settings.autoExportDocument = true
        #expect(model.setAutoExportFolder(exports))
        let seeded = try await seed(model, transcribed(), audio: audio)
        #expect(await model.deleteAudio(of: seeded.id))
        let entry = try #require(model.libraryEntry(id: seeded.id))

        _ = await model.exportDocument(of: entry)?.value

        let documents = try FileManager.default.contentsOfDirectory(atPath: exports.path).filter { $0.hasSuffix(".parola") }
        let written = try #require(documents.first)
        let document = try ParolaDocument.read(at: exports.appendingPathComponent(written))
        #expect(document.audioURL == nil)
        #expect(document.transcript.text == "kept words")
        #expect(document.manifest.audioDeletedAt == entry.audioDeletedAt)
    }

    @Test("deleting a trimmed entry's audio deletes it from the original in Recently Deleted too")
    func deletesTheAudioOfTheOriginal() async throws {
        let model = makeModel("trimmed")
        let audio = try TrimEntryTests.wav()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await seed(model, TrimEntryTests.transcript, audio: audio)
        let outcome = try await model.trimAudio(of: entry.id, removing: [2..<4])

        #expect(await model.deleteAudio(of: entry.id))

        let copy = try #require(await model.library.listDeleted().first { $0.id == outcome.original.id })
        #expect(copy.audioDeletedAt != nil)
        #expect(audioFiles(in: copy).isEmpty)
        #expect(audioFiles(in: entry).isEmpty)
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
