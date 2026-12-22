import AVFoundation
import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Trimming an entry's audio", .serialized)
struct TrimEntryTests {

    /// A 16 kHz mono WAV that AVFoundation reads to its end.
    static func wav(seconds: Double = 10) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-trim-\(UUID().uuidString).wav")
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let frames = AVAudioFrameCount(seconds * 16_000)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<Int(frames) { samples[index] = Float(index % 40) / 4_000 }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
        do {
            let writer = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try writer.write(from: buffer)
        }
        return url
    }

    private static func words(_ segment: Int, _ tokens: [(String, Double, Double)]) -> [WordTiming] {
        tokens.enumerated().map { index, token in
            WordTiming(id: "\(segment)-\(index)", word: token.0, start: token.1, end: token.2, probability: 1)
        }
    }

    static let transcript = Transcript(
        segments: [
            TranscriptSegment(id: 0, start: 0.5, end: 1.5, text: "uno due", words: words(0, [("uno", 0.5, 0.9), ("due", 1.0, 1.4)])),
            TranscriptSegment(id: 1, start: 2.2, end: 3.8, text: "zebra", words: words(1, [("zebra", 2.4, 3.6)])),
            TranscriptSegment(id: 2, start: 6, end: 8, text: "tre quattro", words: words(2, [("tre", 6.2, 6.8), ("quattro", 7, 7.8)])),
        ],
        language: "it", modelName: "stub", durationSeconds: 10
    )

    private func makeModel(_ label: String) -> (AppModel, UndoManager) {
        let model = AppModel(
            skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("trim-\(label)"),
            features: Set(ParolaFeature.allCases)
        )
        model.completionSoundPlayer = {}
        model.settings.playSoundWhenFinished = false
        model.sweptFolders = { [] }
        let undo = UndoManager()
        // No run loop in tests, so the per-event group would never close; explicit groups keep each step one.
        undo.groupsByEvent = false
        model.undoManager = undo
        return (model, undo)
    }

    private func seed(_ model: AppModel) async throws -> LibraryEntry {
        let audio = try Self.wav()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await model.library.add(transcript: Self.transcript, audioSource: audio, title: "Riunione")
        await model.refreshLibraryAndWait()
        return entry
    }

    @Test("a trim of the open transcript moves its lines and its player onto the new time; Undo and Redo swap it back and forth")
    func trimsTheOpenTranscript() async throws {
        let (model, undo) = makeModel("open")
        let entry = try await seed(model)
        _ = try await model.openEntry(entry.id)
        #expect(model.canTrimSelectedEntryAudio)

        let outcome = try await model.trimAudio(of: entry.id, removing: [2..<4])

        #expect(model.transcript?.segments.map(\.id) == [0, 2])
        #expect(model.transcript?.segments.last?.start == 4)
        #expect(abs((model.libraryEntry(id: entry.id)?.durationSeconds ?? 0) - 8) < 0.01)
        #expect(model.sourceFileURL == entry.bundleURL.appendingPathComponent("audio.wav"))
        #expect(model.player != nil)
        #expect(model.deletedEntries.map(\.id) == [outcome.original.id])
        #expect(model.originalCopy(of: entry.id)?.id == outcome.original.id)
        #expect(!model.entryTrims.isTrimming(entry.id))
        #expect(undo.undoActionName == AppModel.trimActionName())

        undo.undo()
        await waitUntil {
            model.transcript?.segments.count == 3 && model.libraryEntry(id: entry.id)?.trimmed == nil
                && model.originalCopy(of: entry.id) == nil && undo.canRedo
        }
        #expect(model.libraryEntry(id: entry.id)?.trimmed == nil)
        #expect(model.originalCopy(of: entry.id) == nil)
        #expect(undo.canRedo)

        undo.redo()
        await waitUntil {
            model.transcript?.segments.count == 2 && abs((model.libraryEntry(id: entry.id)?.durationSeconds ?? 0) - 8) < 0.01
                && model.originalCopy(of: entry.id) != nil && undo.canUndo
        }
        #expect(abs((model.libraryEntry(id: entry.id)?.durationSeconds ?? 0) - 8) < 0.01)
        #expect(model.originalCopy(of: entry.id) != nil)
        #expect(undo.canUndo)
    }

    @Test("an edit made just before the trim is saved first, so what is stored is the edit moved onto the new time")
    func editJustBeforeTheTrim() async throws {
        let (model, _) = makeModel("edit")
        let entry = try await seed(model)
        _ = try await model.openEntry(entry.id)
        model.editSegment(id: 2, newText: "tre quattro cinque")

        _ = try await model.trimAudio(of: entry.id, removing: [2..<4])
        try await Task.sleep(for: .milliseconds(1_300))

        let stored = try await model.library.load(entry.id).document.transcript
        #expect(stored.segments.map(\.id) == [0, 2])
        #expect(stored.segments.last?.text == "tre quattro cinque")
        #expect(stored.segments.last?.start == 4)
    }

    @Test("Undo Trim with the original gone says so, changes nothing and clears the steps under it")
    func undoWithTheOriginalGone() async throws {
        let (model, undo) = makeModel("gone")
        let entry = try await seed(model)
        _ = try await model.openEntry(entry.id)
        model.editSegment(id: 0, newText: "uno due tre")
        let outcome = try await model.trimAudio(of: entry.id, removing: [2..<4])
        try await model.library.purge(outcome.original.id)
        await model.refreshLibraryAndWait()
        let before = model.transcript

        undo.undo()
        await waitUntil { model.nonFatalWarning != nil }

        #expect(model.nonFatalWarning == AppModel.trimFailure(TrimRefusal.originalGone))
        #expect(model.transcript == before)
        #expect(!undo.canUndo)
        #expect(!undo.canRedo)
    }

    @Test("a busy entry, one an AI request works on and one in Recently Deleted can't be trimmed, and a trim under way keeps it busy")
    func blockers() async throws {
        let (model, _) = makeModel("blockers")
        let entry = try await seed(model)
        let busy = AppModel.trimBusyNote()

        model.beginLandingSteps(of: entry.id)
        #expect(model.trimBlocker(for: entry.id) == busy)
        model.endLandingSteps(of: entry.id)
        #expect(model.trimBlocker(for: entry.id) == nil)
        model.entryTrims.running[entry.id] = EntryTrims.Running(stop: AudioTrim.Stop(), progress: 0.4)
        #expect(model.entryAudioIsBusy(entry.id))
        #expect(model.audioDeletionBlocker(for: entry.id) == busy)
        model.entryTrims.running[entry.id] = nil

        var refused: String?
        do {
            try await model.trimAudio(of: "missing", removing: [0..<1])
        } catch let notDone as TrimNotDone {
            refused = notDone.reason
        }
        #expect(refused == "That transcript isn't in the library.")

        model.deleteEntry(entry.id)
        await waitUntil { model.deletedEntries.contains { $0.id == entry.id } }
        #expect(model.trimBlocker(for: entry.id) == "This transcript is in Recently Deleted.")
    }

    @Test("the desktop widgets count a trimmed entry once, at its new length")
    func widgetsCountItOnce() async throws {
        let (model, _) = makeModel("widgets")
        let entry = try await seed(model)

        _ = try await model.trimAudio(of: entry.id, removing: [0..<2])

        let snapshot = DesktopWidgetSnapshot.make(
            entries: model.libraryEntries, latestText: nil, showsTitles: false, showsDictation: false, canRecord: true, take: nil,
            now: entry.createdAt
        )
        #expect(snapshot.latest?.id == entry.id)
        #expect(abs((snapshot.latest?.durationSeconds ?? 0) - 8) < 0.01)
        #expect(model.libraryEntries.filter { $0.id == entry.id }.count == 1)
        #expect(model.libraryEntries.count == 1)
    }

    @Test("the bridge reads the parts to cut as pairs of seconds and refuses anything else")
    func bridgeRanges() throws {
        let ranges = try ParolaAutomationServer.trimRanges(.array([.array([.int(0), .double(1.5)]), .array([.double(8), .int(10)])]))
        #expect(ranges == [0..<1.5, 8..<10])
        #expect(throws: AutomationError.self) { try ParolaAutomationServer.trimRanges(.array([.array([.int(3), .int(2)])])) }
        #expect(throws: AutomationError.self) { try ParolaAutomationServer.trimRanges(.string("0-1")) }
    }
}

extension TrimEntryTests {
    @Test("a chat reply on its way holds a trim off, and a question asked during the swap comes back")
    func chatReplyHoldsOffTrims() async throws {
        let (model, _) = makeModel("chat-reply")
        let entry = try await seed(model)
        let replies = model.aiJobs.chatReplies
        let key = ChatSessionKey(entryID: entry.id, hasTranscript: true)
        let question = ChatMessage(role: .user, text: "What was decided?")
        let silent = TranscriptChatSession(transcript: Transcript(segments: [], language: "en", modelName: "stub"), model: SilentModel())
        #expect(model.trimBlocker(for: entry.id) == nil)

        #expect(replies.ask(question, for: key, in: silent) { _, _ in } != nil)
        #expect(model.trimBlocker(for: entry.id) != nil)
        replies.forget(try #require(replies.turn(for: entry.id)))
        #expect(model.trimBlocker(for: entry.id) == nil)

        model.entryTrims.swapping[entry.id] = ContentStamp(nil)
        #expect(replies.ask(question, for: key, in: silent) { _, _ in } == nil)
        #expect(replies.turn(for: entry.id)?.ending == .unanswered(AIFailure(message: AppModel.trimBusyNote())))
    }

    /// Never says a word.
    private struct SilentModel: LanguageModel {
        func respond(history: [ChatTurn]) async throws -> String { "" }
        func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> { AsyncThrowingStream { _ in } }
    }

    @Test("while a trim or a restore runs, Transcribe Again, the bulk re-run, the bridge's re-run and AI runs on the entry are held off")
    func swapHoldsOffReruns() async throws {
        let (model, _) = makeModel("rerun-gates")
        let entry = try await seed(model)
        _ = try await model.openEntry(entry.id)
        #expect(model.canTranscribeAgain)
        let couldDetect = model.canDetectSpeakersAgain

        model.entryTrims.swapping[entry.id] = ContentStamp(nil)

        #expect(!model.canTranscribeAgain)
        if couldDetect { #expect(!model.canDetectSpeakersAgain) }
        model.retranscribeCurrentEntry(model: "stub", language: nil)
        #expect(model.retranscribeRequest == nil)
        model.askToTranscribeEntriesAgain([entry.id])
        #expect(model.pendingBulkRetranscribe == nil)
        model.extractActionItems()
        #expect(!model.aiJobs.isRunning(.actionItems, for: entry.id))
        #expect(model.actionItemsError?.contains(AppModel.trimBusyNote()) == true)
        let server = try ParolaAutomationServer(model: model)
        let context = AutomationContext(model: model, server: server)
        let commands = Dictionary(uniqueKeysWithValues: server.libraryCommands().map { ($0.name, $0) })
        let rerun = try #require(commands["retranscribeEntry"])
        var refusal: String?
        do {
            _ = try await rerun.handler(try rerun.validate(AutomationArgs(["entryID": .string(entry.id)])), context)
        } catch AutomationError.precondition(let reason) {
            refusal = reason
        }
        withExtendedLifetime(server) {}
        #expect(refusal == AppModel.trimBusyNote())
        model.entryTrims.swapping[entry.id] = nil
    }
}

extension TrimEntryTests {
    @Test("a restore whose transcript can't be read closes the transcript instead of leaving the old one editable")
    func unreadableRestoreClosesTheTranscript() async throws {
        let (model, _) = makeModel("unreadable-restore")
        let entry = try await seed(model)
        _ = try await model.openEntry(entry.id)
        let trim = try await model.trimAudio(of: entry.id, removing: [2..<4])
        try Data("{".utf8).write(to: trim.original.bundleURL.appendingPathComponent("transcript.json"))

        #expect(await model.restoreOriginal(of: entry.id))

        #expect(model.selectedEntryID == nil)
        #expect(model.transcript == nil)
    }

    @Test("a restore changes the row and the open transcript in the same step")
    func restoreChangesRowAndTranscriptTogether() async throws {
        let (model, _) = makeModel("row-and-transcript")
        let entry = try await seed(model)
        _ = try await model.openEntry(entry.id)
        _ = try await model.trimAudio(of: entry.id, removing: [2..<4])
        let restoring = Task { await model.restoreOriginal(of: entry.id) }
        var apart = 0
        var steps = 0
        while model.originalCopy(of: entry.id) != nil || model.entryTrims.isBusy(entry.id), steps < 20_000 {
            let rowRestored = model.libraryEntry(id: entry.id)?.trimmed == nil
            let shownRestored = model.transcript?.segments.count == 3
            if rowRestored != shownRestored { apart += 1 }
            steps += 1
            await Task.yield()
        }
        #expect(await restoring.value)
        #expect(apart == 0)
        #expect(model.transcript?.segments.count == 3)
    }
}

/// Holds whatever waits on it until it is opened.
private actor TrimTestGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

extension TrimEntryTests {
    @Test("a trim waits for the launch's settling of interrupted trims before it starts")
    func trimWaitsForTheLaunchSweep() async throws {
        let (model, _) = makeModel("settling")
        let entry = try await seed(model)
        let gate = TrimTestGate()
        model.entryTrims.settling = Task { await gate.wait() }

        let trimming = Task { try await model.trimAudio(of: entry.id, removing: [2..<4]) }
        for _ in 0..<50 { await Task.yield() }

        #expect(!model.entryTrims.isBusy(entry.id))
        #expect(model.libraryEntry(id: entry.id)?.trimmed == nil)
        await gate.open()
        _ = try await trimming.value
        #expect(model.libraryEntry(id: entry.id)?.trimmed != nil)
    }
}

extension TrimEntryTests {
    @Test("two Undos in one turn: the second waits behind Undo Trim instead of landing pre-trim times on the trimmed recording")
    func secondUndoWaitsForTheSwap() async throws {
        let (model, undo) = makeModel("double-undo")
        let entry = try await seed(model)
        _ = try await model.openEntry(entry.id)
        model.editSegment(id: 0, newText: "uno due tre")
        _ = try await model.trimAudio(of: entry.id, removing: [2..<4])

        undo.undo()
        undo.undo()
        await waitUntil {
            model.transcript?.segments.count == 3 && !model.entryTrims.isBusy(entry.id)
                && model.deletedEntries.contains { $0.replacedBy?.kind == .afterTrim }
        }

        let trimmedCopy = try #require(model.deletedEntries.first { $0.replacedBy?.kind == .afterTrim })
        let kept = try ParolaDocument.read(at: trimmedCopy.bundleURL).transcript
        #expect(kept.segments.map(\.id) == [0, 2])
        #expect(kept.segments.last?.start == 4)
        let live = try await model.library.load(entry.id).document.transcript
        #expect(live.segments.map(\.id) == [0, 1, 2])
        #expect(live.segments.first?.text == "uno due tre")
    }

    @Test("Restore Original locks editing from its first step")
    func restoreLocksEditing() async throws {
        let (model, _) = makeModel("restore-lock")
        let entry = try await seed(model)
        _ = try await model.openEntry(entry.id)
        _ = try await model.trimAudio(of: entry.id, removing: [2..<4])

        let restoring = Task { await model.restoreOriginal(of: entry.id) }
        await Task.yield()

        #expect(model.transcriptEditLockReason != nil)
        #expect(await restoring.value)
        #expect(model.transcriptEditLockReason == nil)
    }
}

extension TrimEntryTests {
    @Test("a trim moves the chat's session key, so an open chat is built again on what the entry now holds")
    func trimRebuildsTheChat() async throws {
        let (model, _) = makeModel("chat-key")
        let entry = try await seed(model)
        _ = try await model.openEntry(entry.id)
        let before = model.chatSessionKey

        _ = try await model.trimAudio(of: entry.id, removing: [2..<4])

        #expect(model.chatSessionKey != before)
    }
}

extension TrimEntryTests {
    @Test("a trim of another entry leaves the open entry's chat session key alone")
    func trimOfAnotherEntryKeepsTheChat() async throws {
        let (model, _) = makeModel("chat-other")
        let open = try await seed(model)
        let other = try await seed(model)
        _ = try await model.openEntry(open.id)
        let before = model.chatSessionKey

        _ = try await model.trimAudio(of: other.id, removing: [2..<4])

        #expect(model.libraryEntry(id: other.id)?.trimmed != nil)
        #expect(model.chatSessionKey == before)
    }
}

extension TrimEntryTests {
    @Test("a trim of an entry that isn't open leaves the undo stack alone")
    func trimOfAnotherEntryRegistersNoUndo() async throws {
        let (model, undo) = makeModel("other-entry")
        let entry = try await seed(model)

        _ = try await model.trimAudio(of: entry.id, removing: [2..<4])

        #expect(!undo.canUndo)
    }

    @Test("Undo Trim refused while the entry is busy says so and stays on top, so no older step lands on the trimmed recording")
    func undoTrimWhileBusyStaysOnTop() async throws {
        let (model, undo) = makeModel("busy-undo")
        let entry = try await seed(model)
        _ = try await model.openEntry(entry.id)
        model.editSegment(id: 0, newText: "uno due tre")
        _ = try await model.trimAudio(of: entry.id, removing: [2..<4])
        model.beginLandingSteps(of: entry.id)

        undo.undo()
        await waitUntil(timeoutMs: 5_000) { undo.undoActionName == AppModel.trimActionName() && model.nonFatalWarning != nil }
        model.endLandingSteps(of: entry.id)

        #expect(model.nonFatalWarning == AppModel.trimBusyNote())
        #expect(model.transcript?.segments.count == 2)
        #expect(undo.undoActionName == AppModel.trimActionName())
    }
}

extension TrimEntryTests {
    @Test("progress goes to the main actor only when it moved a percent, and once at the end")
    func progressIsThrottledBeforeTheHop() {
        let gate = TrimProgressGate()
        let passed = [0.001, 0.004, 0.011, 0.015, 0.5, 0.505, 0.999, 1, 1].filter(gate.passes)
        #expect(passed == [0.011, 0.5, 0.999, 1])
    }
}

extension TrimEntryTests {
    @Test("the entry is locked for editing from the moment a trim is asked for, before the save that goes first")
    func lockedBeforeThePreTrimSave() async throws {
        let (model, _) = makeModel("early-lock")
        let entry = try await seed(model)
        _ = try await model.openEntry(entry.id)
        model.editSegment(id: 2, newText: "tre quattro cinque")

        let trimming = Task { try await model.trimAudio(of: entry.id, removing: [2..<4]) }
        await Task.yield()

        #expect(model.transcriptEditLockReason != nil)
        _ = try await trimming.value
        #expect(model.transcript?.segments.last?.text == "tre quattro cinque")
    }
}

extension TrimEntryTests {
    @Test("Trim, Undo, Redo and Undo on the open transcript, one after another and then all in one go")
    func undoRedoUndoAfterATrim() async throws {
        let (model, undo) = makeModel("undo-redo-undo")
        let entry = try await seed(model)
        _ = try await model.openEntry(entry.id)
        _ = try await model.trimAudio(of: entry.id, removing: [2..<4])

        undo.undo()
        await waitUntil { model.transcript?.segments.count == 3 && !model.entryTrims.isBusy(entry.id) }
        undo.redo()
        await waitUntil { model.transcript?.segments.count == 2 && !model.entryTrims.isBusy(entry.id) }
        undo.undo()
        await waitUntil { model.transcript?.segments.count == 3 && !model.entryTrims.isBusy(entry.id) }
        #expect(model.libraryEntry(id: entry.id)?.trimmed == nil)
        #expect(undo.canRedo)

        undo.redo()
        undo.undo()
        undo.redo()
        await waitUntil { !model.entryTrims.isBusy(entry.id) && undo.canUndo }
        let rowTrimmed = model.libraryEntry(id: entry.id)?.trimmed != nil
        #expect(rowTrimmed == (model.transcript?.segments.count == 2))
    }

    @Test("Trim, Undo, Redo and Undo after a row-menu trim of an entry that isn't open change nothing")
    func undoRedoUndoAfterAnotherEntrysTrim() async throws {
        let (model, undo) = makeModel("other-undo-redo")
        let entry = try await seed(model)
        _ = try await model.trimAudio(of: entry.id, removing: [2..<4])

        undo.undo()
        undo.redo()
        undo.undo()
        await waitUntil { !model.entryTrims.isBusy(entry.id) }

        #expect(model.libraryEntry(id: entry.id)?.trimmed != nil)
        #expect(!undo.canUndo)
        #expect(!undo.canRedo)
    }
}

extension TrimEntryTests {
    @Test("a video entry trims end to end: the open transcript and the player take the trimmed movie, picture and all")
    func trimsAVideoEntry() async throws {
        let (model, _) = makeModel("video")
        let movie = FileManager.default.temporaryDirectory.appendingPathComponent("parola-trim-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: movie) }
        try await TestVideo.write(TestVideo.Spec(seconds: 10), to: movie)
        let entry = try await model.library.add(transcript: Self.transcript, audioSource: movie, title: "Video")
        await model.refreshLibraryAndWait()
        _ = try await model.openEntry(entry.id)
        await waitUntil { model.hasVideo }
        let installs = model.playback.installs

        let outcome = try await model.trimAudio(of: entry.id, removing: [2..<4])

        #expect(model.transcript?.segments.map(\.id) == [0, 2])
        #expect(model.sourceFileURL?.lastPathComponent == "audio.mp4")
        #expect(model.playback.installs > installs)
        await waitUntil { model.hasVideo && model.mediaDurationSeconds.map { abs($0 - 8) < 0.05 } == true }
        let media = try #require(model.sourceFileURL)
        let readout = try await TestVideo.read(media)
        #expect(readout.frames.count == 240)
        #expect(readout.storedFrames == 240)
        #expect(abs((outcome.entry.durationSeconds ?? 0) - 8) < 0.05)
    }

    @Test("the room a trim needs is asked of the library's own disk")
    func roomOnTheLibraryDisk() async throws {
        let (model, _) = makeModel("room")
        let entry = try await seed(model)
        let asked = OSAllocatedUnfairLock<URL?>(initialState: nil)
        model.entryTrims.freeSpace = { url in
            asked.withLock { $0 = url }
            return 0
        }

        await #expect(throws: TrimNotDone.self) { try await model.trimAudio(of: entry.id, removing: [2..<4]) }

        #expect(asked.withLock { $0 } == model.library.libraryURL)
    }

    private func addMovie(_ spec: TestVideo.Spec, named name: String, to model: AppModel) async throws -> LibraryEntry {
        let movie = FileManager.default.temporaryDirectory.appendingPathComponent("parola-trim-\(UUID().uuidString)-\(name)")
        defer { try? FileManager.default.removeItem(at: movie) }
        try await TestVideo.write(spec, to: movie)
        let entry = try await model.library.add(transcript: Self.transcript, audioSource: movie, title: name)
        await model.refreshLibraryAndWait()
        return entry
    }

    @Test("opening the sheet on a two-track file or a video the trim can't take says why at once, with nothing rendered")
    func refusesAsTheSheetOpens() async throws {
        let (model, _) = makeModel("upfront")
        var twoSounds = TestVideo.Spec(seconds: 10)
        twoSounds.secondSoundTrack = true
        var master = TestVideo.Spec(seconds: 10)
        master.codec = .proRes
        let doubled = try await addMovie(twoSounds, named: "doubled.mov", to: model)
        let prores = try await addMovie(master, named: "master.mov", to: model)
        let fine = try await seed(model)

        let doubledReason = await model.trimSheetRefusal(for: doubled.id)
        let proresReason = await model.trimSheetRefusal(for: prores.id)
        let fineReason = await model.trimSheetRefusal(for: fine.id)

        #expect(doubledReason == AppModel.trimFailure(TrimRefusal.severalTracks))
        #expect(proresReason == AppModel.trimFailure(TrimRefusal.videoCodec))
        #expect(fineReason == nil)
        #expect(model.entryTrims.running.isEmpty)
        let scratch = model.library.libraryURL.appendingPathComponent(LibraryStore.trimFolderName)
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
    }
}
