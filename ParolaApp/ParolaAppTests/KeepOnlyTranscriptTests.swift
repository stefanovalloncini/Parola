import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Keeping only the transcript", .serialized)
struct KeepOnlyTranscriptTests {

    @MainActor
    final class WallClock {
        var now = Date(timeIntervalSinceReferenceDate: 820_000_000)
    }

    private static let day: TimeInterval = 24 * 60 * 60

    private func makeModel(
        _ label: String, clock: WallClock, library: URL? = nil, defaults: UserDefaults? = nil,
        ticking: any Clock<Duration> = ContinuousClock()
    ) -> AppModel {
        let model = AppModel(bootstrap: AppBootstrap(
            mode: .test, library: library ?? makeTempLibraryURL("kot-\(label)"), defaultsOverride: defaults ?? temporaryDefaults(),
            sideEffects: [], filePicker: TestFilePicker(), clock: ticking, enabledFeaturesOverride: Set(ParolaFeature.allCases),
            audioRemovalStandIns: .init(now: { clock.now })
        ))
        model.settings.playSoundWhenFinished = false
        model.cardMetadataOperation = { _ in CardMetadata(title: "Titled", summary: "Summed up.") }
        model.sweptFolders = { [] }
        return model
    }

    private func makeFolder(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-kot-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeAudio(in folder: URL? = nil, fileExtension: String = "m4a") throws -> URL {
        let url = (folder ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("parola-kot-\(UUID().uuidString).\(fileExtension)")
        try Data(repeating: 7, count: 4096).write(to: url)
        return url
    }

    private func words(_ text: String = "kept words") -> Transcript {
        Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: text)], language: "en", modelName: "stub")
    }

    @discardableResult
    private func land(
        _ model: AppModel, audio: URL, transcript: Transcript? = nil, kind: RunLanding.Kind = .file, source: EntrySource = .file,
        mayRemoveAudio: Bool = true
    ) async throws -> LibraryEntry {
        let landing = RunLanding(
            kind: kind, transcript: transcript ?? words(), audioSource: audio, source: source, title: "Weekly sync",
            mayRemoveAudio: mayRemoveAudio
        )
        let entry = try await model.land(landing).value
        await model.awaitLandingSteps()
        await model.refreshLibraryAndWait()
        return entry
    }

    private func audioFiles(in entry: LibraryEntry) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: entry.bundleURL.path)) ?? []).filter { $0.hasPrefix("audio.") }
    }

    private func sweep(_ model: AppModel, at date: Date, clock: WallClock) async {
        clock.now = date
        await model.audioRemoval.sweepAudioRemovals()
    }

    // MARK: - The switch

    @Test("with the switch off, a new transcript keeps its audio however long it waits")
    func switchOffDoesNothing() async throws {
        let clock = WallClock()
        let model = makeModel("off", clock: clock)
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }

        let entry = try await land(model, audio: audio)
        let scheduled = model.audioRemoval.pendingAudioRemovals
        let listed = FileManager.default.fileExists(atPath: model.audioRemoval.audioRemovalsFileURL.path)
        await sweep(model, at: clock.now.addingTimeInterval(3 * Self.day), clock: clock)

        #expect(scheduled.isEmpty)
        #expect(!listed)
        #expect(audioFiles(in: entry) == ["audio.m4a"])
        #expect(model.libraryEntry(id: entry.id)?.audioDeletedAt == nil)
    }

    @Test("turning the switch on asks first and off asks nothing; a settings file and the bridge can't turn it on")
    func turningOnAsksFirst() async throws {
        let model = makeModel("ask", clock: WallClock())

        model.audioRemoval.setRemovesTranscribedAudio(true)
        let askedFirst = model.audioRemoval.askingToRemoveTranscribedAudio
        let onBeforeTheAnswer = model.settings.removesTranscribedAudio
        model.audioRemoval.askingToRemoveTranscribedAudio = false
        let onAfterCancel = model.settings.removesTranscribedAudio
        model.audioRemoval.setRemovesTranscribedAudio(true)
        model.audioRemoval.confirmRemovingTranscribedAudio()

        #expect(askedFirst)
        #expect(!onBeforeTheAnswer, "nothing changes before the answer")
        #expect(!onAfterCancel)
        #expect(model.settings.removesTranscribedAudio)
        #expect(model.defaults.bool(.removesTranscribedAudio))
        model.audioRemoval.setRemovesTranscribedAudio(false)
        #expect(!model.settings.removesTranscribedAudio)
        #expect(!model.audioRemoval.askingToRemoveTranscribedAudio)

        let restored = temporaryDefaults()
        SettingsExportService.apply(["removesTranscribedAudio": true], defaults: restored)
        #expect(restored.object(forKey: "removesTranscribedAudio") == nil)
        let backedUp = temporaryDefaults()
        backedUp.set(true, forKey: "removesTranscribedAudio")
        #expect(SettingsExportService.exportPayload(defaults: backedUp)["removesTranscribedAudio"] == nil)
        #expect(!ParolaAutomationServer.writableSettingKeys.contains("removesTranscribedAudio"))
    }

    // MARK: - The day of grace

    @Test("the audio goes a day after the landing and not a second sooner, and the transcript says so as Delete Audio does")
    func audioGoesWhenTheDayIsOver() async throws {
        let clock = WallClock()
        let model = makeModel("grace", clock: clock)
        model.settings.removesTranscribedAudio = true
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let landedAt = clock.now

        let entry = try await land(model, audio: audio)
        let row = try #require(model.audioRemoval.pendingAudioRemovals[entry.id])
        #expect(row.dueAt == landedAt.addingTimeInterval(Self.day))
        #expect(model.audioRemoval.audioRemovalDue(of: entry.id) == row.dueAt)

        await sweep(model, at: row.dueAt.addingTimeInterval(-1), clock: clock)
        #expect(audioFiles(in: entry) == ["audio.m4a"])
        #expect(model.audioRemoval.pendingAudioRemovals[entry.id] == row)

        await sweep(model, at: row.dueAt, clock: clock)
        #expect(audioFiles(in: entry).isEmpty)
        #expect(model.audioRemoval.pendingAudioRemovals.isEmpty)
        let stored = try #require(model.libraryEntry(id: entry.id))
        let deleted = try #require(stored.audioDeletedAt)
        let note = AppModel.audioDeletedNote(on: deleted)
        #expect(model.audioDeletionBlocker(for: entry.id) == note)
        var exportRefusal: String?
        do {
            _ = try AppModel.storedAudioURL(of: stored)
        } catch ParolaError.ioError(let reason) {
            exportRefusal = reason
        }
        #expect(exportRefusal == note)
        _ = try await model.openEntry(entry.id)
        #expect(model.transcript?.text == "kept words")
        #expect(model.player == nil)
        #expect(!model.canTranscribeAgain)
        #expect(model.retranscribeUnavailableReason == note)
    }

    @Test("the bridge turns the switch on through its question, reads what waits, presses Keep Audio and looks as if the day were over")
    func bridgeDrivesTheSwitchAndTheDay() async throws {
        let clock = WallClock()
        let model = makeModel("bridge", clock: clock)
        let server = try ParolaAutomationServer(model: model)
        let context = AutomationContext(model: model, server: server)
        let commands = Dictionary(uniqueKeysWithValues: server.libraryCommands().map { ($0.name, $0) })
        func run(_ name: String, _ args: [String: AutomationValue] = [:]) async throws -> [String: AutomationValue] {
            let command = try #require(commands[name])
            guard case .object(let fields) = try await command.handler(try command.validate(AutomationArgs(args)), context) else {
                throw AutomationError.precondition("\(name) did not reply with an object")
            }
            return fields
        }
        let keptAudio = try makeAudio()
        let goneAudio = try makeAudio()
        defer {
            try? FileManager.default.removeItem(at: keptAudio)
            try? FileManager.default.removeItem(at: goneAudio)
        }

        let asked = try await run("setKeepOnlyTranscript", ["on": .bool(true)])
        #expect(asked["asking"] == .bool(true))
        #expect(asked["on"] == .bool(false), "nothing changes before the answer")
        let cancelled = try await run("answerKeepOnlyTranscript", ["choice": .string("cancel")])
        #expect(cancelled["answered"] == .bool(true))
        #expect(!model.settings.removesTranscribedAudio)
        _ = try await run("setKeepOnlyTranscript", ["on": .bool(true)])
        _ = try await run("answerKeepOnlyTranscript", ["choice": .string("confirm")])
        #expect(model.settings.removesTranscribedAudio)
        let unasked = try await run("answerKeepOnlyTranscript", ["choice": .string("confirm")])
        #expect(unasked["answered"] == .bool(false))

        let kept = try await land(model, audio: keptAudio)
        let gone = try await land(model, audio: goneAudio)
        let listed = try await run("getAudioRemovals")
        guard case .array(let waiting)? = listed["waiting"] else { Issue.record("no waiting list in \(listed)"); return }
        #expect(waiting.count == 2)
        let keeping = try await run("keepEntryAudio", ["entryID": .string(kept.id)])
        #expect(keeping["keeping"] == .array([.string(kept.id)]))

        _ = try await run("sweepAudioRemovals", ["aheadSeconds": .double(Self.day - 60)])
        #expect(audioFiles(in: gone) == ["audio.m4a"], "a minute before the day is over the audio stays")
        let swept = try await run("sweepAudioRemovals", ["aheadSeconds": .double(Self.day)])
        #expect(audioFiles(in: gone).isEmpty)
        #expect(audioFiles(in: kept) == ["audio.m4a"])
        #expect(swept["waiting"] == .array([]))
        #expect(model.audioRemoval.now() == clock.now, "the look leaves the clock as it was")
        let off = try await run("setKeepOnlyTranscript", ["on": .bool(false)])
        #expect(off["on"] == .bool(false))
        withExtendedLifetime(server) {}
    }

    @Test("a quit during the day keeps the removal waiting, and the next launch deletes the audio only once the day is over")
    func quitDuringTheDay() async throws {
        let clock = WallClock()
        let library = makeTempLibraryURL("kot-quit")
        let defaults = temporaryDefaults()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let first = makeModel("quit", clock: clock, library: library, defaults: defaults)
        first.settings.removesTranscribedAudio = true
        let entry = try await land(first, audio: audio)
        let due = try #require(first.audioRemoval.pendingAudioRemovals[entry.id]?.dueAt)

        let next = makeModel("quit", clock: clock, library: library, defaults: defaults)
        await next.refreshLibraryAndWait()
        #expect(next.audioRemoval.audioRemovalDue(of: entry.id) == due)
        await sweep(next, at: due.addingTimeInterval(-60 * 60), clock: clock)
        #expect(audioFiles(in: entry) == ["audio.m4a"])

        await sweep(next, at: due.addingTimeInterval(60), clock: clock)
        #expect(audioFiles(in: entry).isEmpty)
        #expect(next.audioRemoval.pendingAudioRemovals.isEmpty)
        withExtendedLifetime(first) {}
    }

    @Test("audio found a year past its day gets one more, since the clock may have jumped, and only one")
    func aJumpedClockWaitsADay() async throws {
        let clock = WallClock()
        let model = makeModel("jump", clock: clock)
        model.settings.removesTranscribedAudio = true
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await land(model, audio: audio)

        let nextYear = clock.now.addingTimeInterval(365 * Self.day)
        await sweep(model, at: nextYear, clock: clock)
        #expect(audioFiles(in: entry) == ["audio.m4a"])
        #expect(model.audioRemoval.audioRemovalDue(of: entry.id) == nextYear.addingTimeInterval(Self.day))

        await sweep(model, at: nextYear.addingTimeInterval(9 * Self.day), clock: clock)
        #expect(audioFiles(in: entry).isEmpty)
    }

    @Test("Keep Audio keeps it for good, across a quit too, and the switch turned off keeps every audio still waiting")
    func keepAudioKeepsItForGood() async throws {
        let clock = WallClock()
        let library = makeTempLibraryURL("kot-keep")
        let defaults = temporaryDefaults()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeModel("keep", clock: clock, library: library, defaults: defaults)
        model.settings.removesTranscribedAudio = true
        let kept = try await land(model, audio: audio)
        let other = try await land(model, audio: audio)

        model.audioRemoval.keepAudio(of: kept.id)
        let afterKeep = model.audioRemoval.pendingAudioRemovals.keys.sorted()
        let next = makeModel("keep", clock: clock, library: library, defaults: defaults)
        await next.refreshLibraryAndWait()
        await sweep(next, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(afterKeep == [other.id])
        #expect(audioFiles(in: kept) == ["audio.m4a"])
        #expect(audioFiles(in: other).isEmpty)

        let waiting = try await land(next, audio: audio)
        next.audioRemoval.setRemovesTranscribedAudio(false)
        next.settings.removesTranscribedAudio = true
        await sweep(next, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)
        #expect(audioFiles(in: waiting) == ["audio.m4a"])
        withExtendedLifetime(model) {}
    }

    // MARK: - Review findings

    enum ExportOutcome: String, CaseIterable, Sendable {
        case written, noFolder, folderGone, folderReadOnly
    }

    @Test("a take's audio goes only once Auto-Export copied it; a copy that failed or had nowhere to go keeps it and says why",
          arguments: ExportOutcome.allCases)
    func recordingExportMustHaveWritten(outcome: ExportOutcome) async throws {
        let clock = WallClock()
        let model = makeModel("export-\(outcome.rawValue)", clock: clock)
        model.settings.removesTranscribedAudio = true
        model.settings.autoExportRecording = true
        let root = try makeFolder("export")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("Exports").path)
            try? FileManager.default.removeItem(at: root)
        }
        let exports = root.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        switch outcome {
        case .written:
            #expect(model.setAutoExportFolder(exports))
        case .noFolder:
            break
        case .folderGone:
            #expect(model.setAutoExportFolder(exports))
            try FileManager.default.removeItem(at: exports)
        case .folderReadOnly:
            #expect(model.setAutoExportFolder(exports))
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: exports.path)
        }
        let audio = try makeAudio(in: root, fileExtension: "wav")

        let entry = try await land(model, audio: audio, kind: .recording, source: .microphone)
        let scheduled = model.audioRemoval.pendingAudioRemovals[entry.id] != nil
        let warning = model.nonFatalWarning
        let warningTitle = model.nonFatalWarningTitleText
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        if outcome == .written {
            #expect(scheduled)
            #expect(audioFiles(in: entry).isEmpty)
        } else {
            #expect(!scheduled)
            #expect(warning == AudioRemovalController.audioKeptForExportsNote(title: "Weekly sync"))
            #expect(warningTitle == "Audio kept")
            #expect(audioFiles(in: entry) == ["audio.wav"])
            #expect(model.audioRemoval.keptForGood == [entry.id], "what it says holds for later launches and the other rule")
        }
    }

    @Test("a file run from a folder that gets cleared is the only copy: when its transcript files can't reach Auto-Export, its audio stays",
          arguments: [false, true])
    func clearedFolderFileKeepsAudioWhenExportsFail(folderChosenThenGone: Bool) async throws {
        let clock = WallClock()
        let model = makeModel("swept-\(folderChosenThenGone)", clock: clock)
        model.settings.removesTranscribedAudio = true
        let swept = try makeFolder("swept")
        defer { try? FileManager.default.removeItem(at: swept) }
        model.sweptFolders = { [swept] }
        let txt = try #require(ExportPreset.builtIn(for: .txt))
        model.autoExportRules = [AutoExportRule(sourceExtensions: [], presetIDs: [txt.id])]
        if folderChosenThenGone {
            let exports = try makeFolder("swept-exports")
            #expect(model.setAutoExportFolder(exports))
            try FileManager.default.removeItem(at: exports)
        }
        let audio = try makeAudio(in: swept)

        let entry = try await land(model, audio: audio)
        let scheduled = model.audioRemoval.pendingAudioRemovals[entry.id] != nil
        let warning = model.nonFatalWarning
        let warningTitle = model.nonFatalWarningTitleText
        try FileManager.default.removeItem(at: audio)
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(!scheduled)
        #expect(warning == AudioRemovalController.audioKeptForExportsNote(title: "Weekly sync"))
        #expect(warningTitle == "Audio kept")
        #expect(audioFiles(in: entry) == ["audio.m4a"])
    }

    @Test("a take brought back after a crash keeps its audio, though it lands as a recording with words")
    func crashRecoveredTakeKeepsAudio() async throws {
        let clock = WallClock()
        let library = makeTempLibraryURL("kot-recovered")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("parola-kot-\(UUID().uuidString).wav")
        try Self.silentWAV().write(to: wav)
        defer { try? FileManager.default.removeItem(at: wav) }
        let checkpoint = RecoveryCheckpoint(
            kind: .recording, startedAt: Date(), modelName: "stub", language: "en",
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "said before the crash")], audioURL: wav
        )
        try JSONEncoder().encode(checkpoint).write(to: library.appendingPathComponent("recovery.json"))
        let defaults = temporaryDefaults()
        defaults.set(true, forKey: SettingKey.removesTranscribedAudio.rawValue)
        let model = makeModel("recovered", clock: clock, library: library, defaults: defaults)
        #expect(model.settings.removesTranscribedAudio)

        model.acceptPendingRecovery()
        await waitUntil { await model.library.list().isEmpty == false }
        await waitUntil { !model.hasPendingTakeWork }
        await model.awaitLandingSteps()
        let listed = await model.library.list()
        let entry = try #require(listed.first)
        let scheduled = model.audioRemoval.pendingAudioRemovals[entry.id] != nil
        await model.refreshLibraryAndWait()
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(!scheduled)
        #expect(audioFiles(in: entry) == ["audio.wav"])
    }

    @Test("a transcript that can't stand in for its audio keeps it: no words, audio read as silence, a guessed language, a merged track that was either")
    func transcriptThatCantStandInKeepsAudio() async throws {
        let clock = WallClock()
        let model = makeModel("wordless", clock: clock)
        model.settings.removesTranscribedAudio = true
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        var silenced = words()
        silenced.skippedAudio = SkippedAudio(seconds: 42, places: 1)
        var guessed = words()
        guessed.languageDetection = .assumed("en")
        var unsure = words()
        unsure.hasUnsureTrack = true

        let heardNothing = try await land(model, audio: audio, transcript: Transcript(segments: [], language: "en", modelName: "stub"))
        let blank = try await land(model, audio: audio, transcript: words("   "))
        let readAsSilence = try await land(model, audio: audio, transcript: silenced)
        let languageGuessed = try await land(model, audio: audio, transcript: guessed)
        let trackUnsure = try await land(model, audio: audio, transcript: unsure)
        let scheduled = model.audioRemoval.pendingAudioRemovals
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(scheduled.isEmpty)
        for entry in [heardNothing, blank, readAsSilence, languageGuessed, trackUnsure] {
            #expect(audioFiles(in: entry) == ["audio.m4a"])
        }
    }

    @Test("the same look is taken again when the day is over: a transcript that no longer stands in for its audio keeps it")
    func transcriptThatStopsStandingInKeepsAudio() async throws {
        let clock = WallClock()
        let model = makeModel("no-longer", clock: clock)
        model.settings.removesTranscribedAudio = true
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let silenced = try await land(model, audio: audio)
        let guessed = try await land(model, audio: audio)
        let scheduled = model.audioRemoval.pendingAudioRemovals.keys.sorted()

        var readAsSilence = words()
        readAsSilence.skippedAudio = SkippedAudio(seconds: 3, places: 2)
        try await model.library.updateTranscript(readAsSilence, for: silenced.id)
        var languageGuessed = words()
        languageGuessed.languageDetection = .assumed("en")
        try await model.library.updateTranscript(languageGuessed, for: guessed.id)
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(scheduled == [silenced.id, guessed.id].sorted())
        #expect(audioFiles(in: silenced) == ["audio.m4a"])
        #expect(audioFiles(in: guessed) == ["audio.m4a"])
        #expect(model.audioRemoval.pendingAudioRemovals.isEmpty)
    }

    @Test("a mic track the take couldn't fold in, or one handed to the entry later, keeps the entry's audio, even while it is on its way")
    func micTrackKeepsAudio() async throws {
        let clock = WallClock()
        let model = makeModel("mic", clock: clock)
        model.settings.removesTranscribedAudio = true
        let folder = try makeFolder("mic")
        defer { try? FileManager.default.removeItem(at: folder) }
        let take = try makeAudio(in: folder, fileExtension: "wav")
        let mic = try makeAudio(in: folder, fileExtension: "wav")
        model.pendingMicTracks[take] = StoppedMicTrack(file: mic, offset: 0)

        let saved = try await model.saveTake(
            words(), audio: take, title: "Board call", source: .systemAudio, category: .meeting, landingAs: .recording,
            recovery: nil, mayRemoveAudio: true
        ).value
        await model.awaitLandingSteps()
        await waitUntil { !model.hasPendingTakeWork }
        let unfoldedScheduled = model.audioRemoval.pendingAudioRemovals[saved.id] != nil

        let later = try await land(model, audio: try makeAudio(in: folder))
        let scheduledBeforeTheMic = model.audioRemoval.pendingAudioRemovals[later.id] != nil
        let secondMic = StoppedMicTrack(file: try makeAudio(in: folder, fileExtension: "wav"), offset: 0)
        let gate = HeldMicTrack()
        model.beforeMicTrackRecorded = { await gate.hold() }
        let keeping = Task { await model.keepMicTrack(secondMic, forEntry: later.id) }
        await waitUntil { gate.isHolding }
        await model.refreshLibraryAndWait()
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)
        let laterAudioWhileOnItsWay = audioFiles(in: later)
        gate.release()
        _ = await keeping.value
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(!unfoldedScheduled)
        #expect(audioFiles(in: saved) == ["audio.wav"])
        #expect(scheduledBeforeTheMic)
        #expect(laterAudioWhileOnItsWay == ["audio.m4a"])
        #expect(audioFiles(in: later) == ["audio.m4a"])
    }

    @Test("Transcribe Again and a take's Retry keep the audio, and an entry the library already had is never scheduled")
    func rerunsAndOlderEntriesKeepAudio() async throws {
        let clock = WallClock()
        let model = makeModel("rerun", clock: clock)
        model.settings.removesTranscribedAudio = true
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }

        let rerun = try await land(model, audio: audio)
        let scheduledFirst = model.audioRemoval.pendingAudioRemovals[rerun.id] != nil
        _ = try await model.land(.rerun(of: rerun.id, transcript: words("again"))).value
        await model.awaitLandingSteps()

        let failedTake = try await land(
            model, audio: audio, transcript: Transcript(segments: [], language: "en", modelName: ""), kind: .salvagedTake,
            source: .microphone, mayRemoveAudio: false
        )
        let retry = RunLanding(
            kind: .retriedTake, transcript: words("retried"), audioSource: audio, source: .microphone, rerunEntryID: failedTake.id
        )
        _ = try await model.land(retry).value
        await model.awaitLandingSteps()

        let older = try await model.library.add(transcript: words("from before"), audioSource: audio)
        await model.refreshLibraryAndWait()
        var pass = RunLanding.livePass(of: older.id, transcript: words("full pass"), expecting: try await model.library.edits(of: older.id))
        pass.mayRemoveAudio = true
        _ = try await model.land(pass).value
        await model.awaitLandingSteps()
        await model.refreshLibraryAndWait()
        let scheduled = model.audioRemoval.pendingAudioRemovals
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(scheduledFirst)
        #expect(scheduled.isEmpty)
        #expect(audioFiles(in: rerun) == ["audio.m4a"])
        #expect(audioFiles(in: failedTake) == ["audio.m4a"])
        #expect(audioFiles(in: older) == ["audio.m4a"])
    }

    @Test("two landings of one entry: the first to end leaves the call to the other, and a re-run among them keeps the audio")
    func overlappingLandingsOfOneEntry() async throws {
        let clock = WallClock()
        let model = makeModel("overlap", clock: clock)
        model.settings.removesTranscribedAudio = true
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let live = try await land(model, audio: audio, kind: .liveTake, source: .systemAudio, mayRemoveAudio: false)

        func fullPass(_ text: String) async throws -> RunLanding {
            var pass = RunLanding.livePass(of: live.id, transcript: words(text), expecting: try await model.library.edits(of: live.id))
            pass.mayRemoveAudio = true
            return pass
        }
        model.beginLandingSteps(of: live.id)
        _ = try await model.land(try await fullPass("first pass")).value
        await model.awaitLandingSteps()
        let scheduledWhileTheOtherRuns = model.audioRemoval.pendingAudioRemovals[live.id] != nil
        model.endLandingSteps(of: live.id)
        _ = try await model.land(try await fullPass("second pass")).value
        await model.awaitLandingSteps()
        let scheduledOnceAlone = model.audioRemoval.pendingAudioRemovals[live.id] != nil

        let other = try await land(model, audio: audio, kind: .liveTake, source: .systemAudio, mayRemoveAudio: false)
        var otherPass = RunLanding.livePass(of: other.id, transcript: words("pass"), expecting: try await model.library.edits(of: other.id))
        otherPass.mayRemoveAudio = true
        let passing = model.land(otherPass)
        let rerunning = model.land(.rerun(of: other.id, transcript: words("again")))
        _ = try? await passing.value
        _ = try await rerunning.value
        await waitUntil { model.entriesFinishingLanding[other.id] == nil }
        await model.awaitLandingSteps()
        let scheduledWithARerun = model.audioRemoval.pendingAudioRemovals[other.id] != nil

        let rerunFirst = try await land(model, audio: audio, kind: .liveTake, source: .systemAudio, mayRemoveAudio: false)
        _ = try await model.land(.rerun(of: rerunFirst.id, transcript: words("again"))).value
        await model.awaitLandingSteps()
        var passAfter = RunLanding.livePass(
            of: rerunFirst.id, transcript: words("pass"), expecting: try await model.library.edits(of: rerunFirst.id)
        )
        passAfter.mayRemoveAudio = true
        _ = try await model.land(passAfter).value
        await model.awaitLandingSteps()
        let scheduledAfterARerun = model.audioRemoval.pendingAudioRemovals[rerunFirst.id] != nil

        #expect(!scheduledWhileTheOtherRuns)
        #expect(scheduledOnceAlone)
        #expect(!scheduledWithARerun)
        #expect(!scheduledAfterARerun)
    }

    @Test("an entry playing when its day is over keeps its audio until a later look finds it stopped; a pause deletes nothing")
    func playingWaitsAndAPauseDeletesNothing() async throws {
        let clock = WallClock()
        let model = makeModel("playing", clock: clock)
        model.settings.removesTranscribedAudio = true
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await land(model, audio: audio)
        _ = try await model.openEntry(entry.id)

        model.playback.isPlaying = true
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)
        let whilePlaying = audioFiles(in: entry)
        let stillWaiting = model.audioRemoval.pendingAudioRemovals[entry.id] != nil
        model.playback.isPlaying = false
        await settle()
        let afterThePause = audioFiles(in: entry)
        await model.audioRemoval.sweepAudioRemovals()

        #expect(whilePlaying == ["audio.m4a"])
        #expect(stillWaiting)
        #expect(afterThePause == ["audio.m4a"])
        #expect(audioFiles(in: entry).isEmpty)
    }

    @Test("a trim keeps the audio: the trimmed recording and its original in Recently Deleted are both there when the day is over")
    func trimKeepsAudio() async throws {
        let clock = WallClock()
        let model = makeModel("trim", clock: clock)
        model.settings.removesTranscribedAudio = true
        let audio = try TrimEntryTests.wav()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await land(model, audio: audio, transcript: TrimEntryTests.transcript)
        let row = try #require(model.audioRemoval.pendingAudioRemovals[entry.id])

        let outcome = try await model.trimAudio(of: entry.id, removing: [2..<4])
        #expect(model.audioRemoval.pendingAudioRemovals[entry.id] == nil)
        await sweep(model, at: row.dueAt.addingTimeInterval(Self.day), clock: clock)

        #expect(audioFiles(in: entry) == ["audio.wav"])
        #expect(audioFiles(in: outcome.original) == ["audio.wav"])
    }

    @Test("a transcript moved to Recently Deleted keeps its audio, after it is restored too")
    func recentlyDeletedKeepsAudio() async throws {
        let clock = WallClock()
        let model = makeModel("trash", clock: clock)
        model.settings.removesTranscribedAudio = true
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await land(model, audio: audio)
        let scheduled = model.audioRemoval.pendingAudioRemovals[entry.id] != nil

        model.deleteEntry(entry.id)
        await waitUntil { model.audioRemoval.pendingAudioRemovals[entry.id] == nil }
        model.restoreEntry(entry.id)
        await waitUntil { await model.library.list().contains { $0.id == entry.id } }
        await model.refreshLibraryAndWait()
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(scheduled)
        #expect(audioFiles(in: entry) == ["audio.m4a"])
    }

    @Test("a Keep the disk wouldn't take still holds at the next launch: the list it couldn't bring up to date is dropped, not read")
    func keepThatCouldNotBeSavedHolds() async throws {
        let clock = WallClock()
        let library = makeTempLibraryURL("kot-unsaved-keep")
        let defaults = temporaryDefaults()
        let audio = try makeAudio()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library.path)
            try? FileManager.default.removeItem(at: audio)
        }
        let first = makeModel("unsaved-keep", clock: clock, library: library, defaults: defaults)
        first.settings.removesTranscribedAudio = true
        let kept = try await land(first, audio: audio)
        let listed = try Data(contentsOf: first.audioRemoval.audioRemovalsFileURL)

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: library.path)
        first.audioRemoval.keepAudio(of: kept.id)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library.path)
        let leftOnDisk = try Data(contentsOf: first.audioRemoval.audioRemovalsFileURL)
        let unsure = defaults.bool(forKey: AudioRemovalController.audioRemovalsUnsureKey)

        let next = makeModel("unsaved-keep", clock: clock, library: library, defaults: defaults)
        await next.refreshLibraryAndWait()
        let loaded = next.audioRemoval.pendingAudioRemovals
        await sweep(next, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(leftOnDisk == listed, "the disk still names the audio that was kept")
        #expect(unsure)
        #expect(loaded.isEmpty)
        #expect(audioFiles(in: kept) == ["audio.m4a"])
        #expect(!FileManager.default.fileExists(atPath: next.audioRemoval.audioRemovalsFileURL.path))
        #expect(!defaults.bool(forKey: AudioRemovalController.audioRemovalsUnsureKey))
        withExtendedLifetime(first) {}
    }

    @Test("a library brought back from a backup keeps the audio it brings back, though its list still names that audio")
    func restoredLibraryKeepsAudio() async throws {
        let clock = WallClock()
        let library = makeTempLibraryURL("kot-restore")
        let defaults = temporaryDefaults()
        let audio = try makeAudio()
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent("parola-kot-backup-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: audio)
            try? FileManager.default.removeItem(at: backup)
        }
        let first = makeModel("restore", clock: clock, library: library, defaults: defaults)
        first.settings.removesTranscribedAudio = true
        let entry = try await land(first, audio: audio)
        try FileManager.default.copyItem(at: library, to: backup)
        await sweep(first, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)
        let goneOnItsDay = audioFiles(in: entry).isEmpty

        try FileManager.default.removeItem(at: library)
        try FileManager.default.copyItem(at: backup, to: library)
        let next = makeModel("restore", clock: clock, library: library, defaults: defaults)
        await next.refreshLibraryAndWait()
        let listedAgain = next.audioRemoval.pendingAudioRemovals[entry.id] != nil
        await sweep(next, at: clock.now, clock: clock)

        #expect(goneOnItsDay)
        #expect(listedAgain, "the restored list names the restored audio")
        #expect(audioFiles(in: entry) == ["audio.m4a"])
        #expect(next.audioRemoval.pendingAudioRemovals.isEmpty)
        withExtendedLifetime(first) {}
    }

    @Test("a list that can't be read at launch is deleted, so no later launch reads it back, and every audio stays",
          arguments: [false, true])
    func unreadableListIsDropped(corrupt: Bool) async throws {
        let clock = WallClock()
        let library = makeTempLibraryURL("kot-unreadable")
        let defaults = temporaryDefaults()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let first = makeModel("unreadable", clock: clock, library: library, defaults: defaults)
        first.settings.removesTranscribedAudio = true
        let entry = try await land(first, audio: audio)
        let list = first.audioRemoval.audioRemovalsFileURL
        if corrupt {
            try Data("not a list".utf8).write(to: list)
        } else {
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: list.path)
        }

        let unreadable = makeModel("unreadable", clock: clock, library: library, defaults: defaults)
        let readThere = unreadable.audioRemoval.pendingAudioRemovals
        let leftThere = FileManager.default.fileExists(atPath: list.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: list.path)
        let next = makeModel("unreadable", clock: clock, library: library, defaults: defaults)
        await next.refreshLibraryAndWait()
        await sweep(next, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(readThere.isEmpty)
        #expect(!leftThere)
        #expect(next.audioRemoval.pendingAudioRemovals.isEmpty)
        #expect(audioFiles(in: entry) == ["audio.m4a"])
        #expect(!defaults.bool(forKey: AudioRemovalController.audioRemovalsUnsureKey))
        withExtendedLifetime([first, unreadable]) {}
    }

    @Test("an edit not yet saved makes a due removal wait, so nothing suspends between the last look and the delete")
    func unsavedEditMakesTheRemovalWait() async throws {
        let clock = WallClock()
        let model = makeModel("edit", clock: clock, ticking: TestClock())
        model.settings.removesTranscribedAudio = true
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await land(model, audio: audio)
        _ = try await model.openEntry(entry.id)
        model.transcript?.segments[0].text = "kept words, edited"
        model.persistCurrentTranscriptIfLoaded()

        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)
        let whileEditing = audioFiles(in: entry)
        let stillWaiting = model.audioRemoval.pendingAudioRemovals[entry.id] != nil
        let saved = await model.flushPendingTranscriptSave()
        await model.audioRemoval.sweepAudioRemovals()
        let stored = try await model.library.load(entry.id).document.transcript

        #expect(whileEditing == ["audio.m4a"])
        #expect(stillWaiting)
        #expect(saved)
        #expect(audioFiles(in: entry).isEmpty)
        #expect(stored.text == "kept words, edited")
    }

    @Test("the question says where recordings are kept: nowhere else unless Auto-Export copies them, and then in which folder")
    func questionSaysWhereRecordingsAreKept() throws {
        let model = makeModel("question", clock: WallClock())
        let folder = try makeFolder("question")
        defer { try? FileManager.default.removeItem(at: folder) }
        let nowhere = AudioRemovalController.removingAudioQuestion(copiedTo: nil)

        let withNothingChosen = model.audioRemoval.removingAudioQuestion
        #expect(model.setAutoExportFolder(folder))
        let withRecordingsNotCopied = model.audioRemoval.removingAudioQuestion
        model.settings.autoExportRecording = true
        let copied = model.audioRemoval.removingAudioQuestion
        let chosen = try #require(model.settings.autoExportFolder?.path)

        #expect(withNothingChosen == nowhere)
        #expect(withRecordingsNotCopied == nowhere)
        #expect(nowhere.contains("Parola keeps your recordings nowhere else, so their sound is gone for good."))
        #expect(copied == AudioRemovalController.removingAudioQuestion(copiedTo: (chosen as NSString).abbreviatingWithTildeInPath))
        #expect(copied.contains("Auto-Export saves a copy of each recording in “"))
        #expect(!copied.contains("nowhere else"))
        for question in [nowhere, copied] {
            #expect(question.contains("from your library"))
            #expect(question.contains("Files you added stay where they are."))
        }
    }

    @MainActor
    private final class HeldMicTrack {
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

    private static func silentWAV() -> Data {
        return TestAudio.silence()
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Keeping only the transcript of real runs", .serialized)
    struct KeepOnlyTranscriptRunTests {
        private static let heard = [TranscriptSegmentSeed(start: 0, end: 1, text: "words from the run")]

        private func makeModel(_ label: String, translating: Bool) async -> AppModel {
            let model = AppModel(bootstrap: AppBootstrap(
                mode: .test, library: makeTempLibraryURL("kot-run-\(label)"), defaultsOverride: temporaryDefaults(),
                sideEffects: [], filePicker: TestFilePicker(), enabledFeaturesOverride: Set(ParolaFeature.allCases)
            ))
            model.settings.recordingCountInSeconds = 0
            model.freeDiskSpaceProvider = { 50_000_000_000 }
            model.cardMetadataOperation = { _ in nil }
            model.settings.playSoundWhenFinished = false
            await model.pinModel("openai_whisper-tiny")
            model.settings.translate = translating
            model.settings.removesTranscribedAudio = true
            return model
        }

        /// Whether the entry the run landed waits for its removal, once its landing steps are over.
        private func scheduled(_ model: AppModel) async throws -> Bool {
            let entry = try #require(await landedEntry(model, timeoutMs: 15_000))
            await model.awaitLandingSteps()
            await waitUntil { model.entriesFinishingLanding[entry.id] == nil }
            return model.audioRemoval.pendingAudioRemovals[entry.id] != nil
        }

        @Test("a file run that transcribed gets its removal; one that translated keeps its audio", arguments: [false, true])
        func fileRun(translating: Bool) async throws {
            let wav = try tempWAV("kot-file")
            defer { try? FileManager.default.removeItem(at: wav) }
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(segments: Self.heard))
                let model = await makeModel("file-\(translating)", translating: translating)

                model.transcribe(fileURL: wav)

                let waits = try await scheduled(model)
                #expect(waits == !translating)
            }
        }

        @Test("a recorded take that transcribed gets its removal; one that translated keeps its audio", arguments: [false, true])
        func recordedTake(translating: Bool) async throws {
            let wav = try tempWAV("kot-take")
            defer { try? FileManager.default.removeItem(at: wav) }
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(segments: Self.heard))
                let model = await makeModel("take-\(translating)", translating: translating)

                recordAndStop(model, audio: wav, seconds: 1)

                let waits = try await scheduled(model)
                #expect(waits == !translating)
            }
        }

        @Test("a live take whose live text transcribed gets its removal; one that translated keeps its audio", arguments: [false, true])
        func liveTake(translating: Bool) async throws {
            let wav = try makeTakeWAV("kot-live", seconds: 1)
            defer { try? FileManager.default.removeItem(at: wav) }
            try await withMocksCleared([.audioSource, .streaming]) {
                MockStreamingTranscriberRegistry.shared.install(MockTranscriberResponse(
                    segments: Self.heard, partials: ["words"], delayMs: 100, recordedAudio: wav
                ))
                let model = await makeModel("live-\(translating)", translating: translating)
                model.settings.useStreaming = true
                model.startRecording(source: .microphone)
                let recording = await waitUntil(timeoutMs: 30_000) { model.recording?.state == .recording }
                try #require(recording)

                model.stopRecordingAndTranscribe()

                let waits = try await scheduled(model)
                #expect(waits == !translating)
            }
        }

        @Test("a take a new recording stopped, transcribed once that recording is over, keeps its audio for good")
        func takeTranscribedAfterARecordingKeepsAudio() async throws {
            let take = try tempWAV("kot-later-take")
            let recording = try tempWAV("kot-later-recording")
            defer {
                try? FileManager.default.removeItem(at: take)
                try? FileManager.default.removeItem(at: recording)
            }
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(segments: Self.heard))
                let model = await makeModel("later", translating: false)
                let saved = try await model.saveTake(
                    AppModel.untranscribedTranscript(of: take, language: nil), audio: take, title: "Earlier take (not transcribed)",
                    source: .microphone, category: .transcription, landingAs: .salvagedTake, recovery: nil
                ).value
                model.installTestTake(source: .microphone, liveSource: StubSource(url: recording))
                model.transcribeAfterRecording(saved)
                model.endTestTake()

                let transcribed = await waitUntil { (try? await model.library.load(saved.id).document.transcript.text) == "words from the run" }
                await model.awaitLandingSteps()
                await waitUntil { model.entriesFinishingLanding[saved.id] == nil }

                #expect(transcribed)
                #expect(model.audioRemoval.pendingAudioRemovals[saved.id] == nil)
                #expect(model.audioRemoval.entriesKeepingAudio.contains(saved.id))
            }
        }

        @Test("a queued file that transcribed gets its removal; one that translated keeps its audio", arguments: [false, true])
        func queuedFile(translating: Bool) async throws {
            let wav = try tempWAV("kot-queue")
            defer { try? FileManager.default.removeItem(at: wav) }
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(segments: Self.heard))
                let model = await makeModel("queue-\(translating)", translating: translating)

                model.addBatchFiles([wav])

                let waits = try await scheduled(model)
                #expect(waits == !translating)
            }
        }
    }
}
