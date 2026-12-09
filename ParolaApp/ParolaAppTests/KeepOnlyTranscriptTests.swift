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
        _ label: String, clock: WallClock, library: URL? = nil, defaults: UserDefaults? = nil
    ) -> AppModel {
        let model = AppModel(bootstrap: AppBootstrap(
            mode: .test, library: library ?? makeTempLibraryURL("kot-\(label)"), defaultsOverride: defaults ?? temporaryDefaults(),
            sideEffects: [], filePicker: TestFilePicker(), enabledFeaturesOverride: Set(ParolaFeature.allCases)
        ))
        model.playSoundWhenFinished = false
        model.cardMetadataOperation = { _ in CardMetadata(title: "Titled", summary: "Summed up.") }
        model.sweptFolders = { [] }
        model.audioRemovalNow = { clock.now }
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
        await model.sweepAudioRemovals()
    }

    // MARK: - The switch

    @Test("with the switch off, a new transcript keeps its audio however long it waits")
    func switchOffDoesNothing() async throws {
        let clock = WallClock()
        let model = makeModel("off", clock: clock)
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }

        let entry = try await land(model, audio: audio)
        let scheduled = model.pendingAudioRemovals
        let listed = FileManager.default.fileExists(atPath: model.audioRemovalsFileURL.path)
        await sweep(model, at: clock.now.addingTimeInterval(3 * Self.day), clock: clock)

        #expect(scheduled.isEmpty)
        #expect(!listed)
        #expect(audioFiles(in: entry) == ["audio.m4a"])
        #expect(model.libraryEntry(id: entry.id)?.audioDeletedAt == nil)
    }

    @Test("turning the switch on asks first and off asks nothing; a settings file and the bridge can't turn it on")
    func turningOnAsksFirst() async throws {
        let model = makeModel("ask", clock: WallClock())

        model.setRemovesTranscribedAudio(true)
        let askedFirst = model.askingToRemoveTranscribedAudio
        let onBeforeTheAnswer = model.removesTranscribedAudio
        model.askingToRemoveTranscribedAudio = false
        let onAfterCancel = model.removesTranscribedAudio
        model.setRemovesTranscribedAudio(true)
        model.confirmRemovingTranscribedAudio()

        #expect(askedFirst)
        #expect(!onBeforeTheAnswer, "nothing changes before the answer")
        #expect(!onAfterCancel)
        #expect(model.removesTranscribedAudio)
        #expect(model.defaults.bool(.removesTranscribedAudio))
        model.setRemovesTranscribedAudio(false)
        #expect(!model.removesTranscribedAudio)
        #expect(!model.askingToRemoveTranscribedAudio)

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
        model.removesTranscribedAudio = true
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let landedAt = clock.now

        let entry = try await land(model, audio: audio)
        let row = try #require(model.pendingAudioRemovals[entry.id])
        #expect(row.dueAt == landedAt.addingTimeInterval(Self.day))
        #expect(model.audioRemovalDue(of: entry.id) == row.dueAt)

        await sweep(model, at: row.dueAt.addingTimeInterval(-1), clock: clock)
        #expect(audioFiles(in: entry) == ["audio.m4a"])
        #expect(model.pendingAudioRemovals[entry.id] == row)

        await sweep(model, at: row.dueAt, clock: clock)
        #expect(audioFiles(in: entry).isEmpty)
        #expect(model.pendingAudioRemovals.isEmpty)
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

    @Test("a quit during the day keeps the removal waiting, and the next launch deletes the audio only once the day is over")
    func quitDuringTheDay() async throws {
        let clock = WallClock()
        let library = makeTempLibraryURL("kot-quit")
        let defaults = temporaryDefaults()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let first = makeModel("quit", clock: clock, library: library, defaults: defaults)
        first.removesTranscribedAudio = true
        let entry = try await land(first, audio: audio)
        let due = try #require(first.pendingAudioRemovals[entry.id]?.dueAt)

        let next = makeModel("quit", clock: clock, library: library, defaults: defaults)
        await next.refreshLibraryAndWait()
        #expect(next.audioRemovalDue(of: entry.id) == due)
        await sweep(next, at: due.addingTimeInterval(-60 * 60), clock: clock)
        #expect(audioFiles(in: entry) == ["audio.m4a"])

        await sweep(next, at: due.addingTimeInterval(60), clock: clock)
        #expect(audioFiles(in: entry).isEmpty)
        #expect(next.pendingAudioRemovals.isEmpty)
        withExtendedLifetime(first) {}
    }

    @Test("Keep Audio keeps it for good, across a quit too, and the switch turned off keeps every audio still waiting")
    func keepAudioKeepsItForGood() async throws {
        let clock = WallClock()
        let library = makeTempLibraryURL("kot-keep")
        let defaults = temporaryDefaults()
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = makeModel("keep", clock: clock, library: library, defaults: defaults)
        model.removesTranscribedAudio = true
        let kept = try await land(model, audio: audio)
        let other = try await land(model, audio: audio)

        model.keepAudio(of: kept.id)
        let afterKeep = model.pendingAudioRemovals.keys.sorted()
        let next = makeModel("keep", clock: clock, library: library, defaults: defaults)
        await next.refreshLibraryAndWait()
        await sweep(next, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(afterKeep == [other.id])
        #expect(audioFiles(in: kept) == ["audio.m4a"])
        #expect(audioFiles(in: other).isEmpty)

        let waiting = try await land(next, audio: audio)
        next.setRemovesTranscribedAudio(false)
        next.removesTranscribedAudio = true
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
        model.removesTranscribedAudio = true
        model.autoExportRecording = true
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
        let scheduled = model.pendingAudioRemovals[entry.id] != nil
        let warning = model.nonFatalWarning
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        if outcome == .written {
            #expect(scheduled)
            #expect(audioFiles(in: entry).isEmpty)
        } else {
            #expect(!scheduled)
            #expect(warning == AppModel.audioKeptForExportsNote(title: "Weekly sync"))
            #expect(audioFiles(in: entry) == ["audio.wav"])
        }
    }

    @Test("a file run from a folder that gets cleared is the only copy: when its transcript files can't reach Auto-Export, its audio stays",
          arguments: [false, true])
    func clearedFolderFileKeepsAudioWhenExportsFail(folderChosenThenGone: Bool) async throws {
        let clock = WallClock()
        let model = makeModel("swept-\(folderChosenThenGone)", clock: clock)
        model.removesTranscribedAudio = true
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
        let scheduled = model.pendingAudioRemovals[entry.id] != nil
        let warning = model.nonFatalWarning
        try FileManager.default.removeItem(at: audio)
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(!scheduled)
        #expect(warning == AppModel.audioKeptForExportsNote(title: "Weekly sync"))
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
        #expect(model.removesTranscribedAudio)

        model.acceptPendingRecovery()
        await waitUntil { await model.library.list().isEmpty == false }
        await waitUntil { !model.hasPendingTakeWork }
        await model.awaitLandingSteps()
        let listed = await model.library.list()
        let entry = try #require(listed.first)
        let scheduled = model.pendingAudioRemovals[entry.id] != nil
        await model.refreshLibraryAndWait()
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(!scheduled)
        #expect(audioFiles(in: entry) == ["audio.wav"])
    }

    @Test("a transcript with no words keeps its audio: a run that heard nothing, or lines of nothing but spaces")
    func wordlessTranscriptKeepsAudio() async throws {
        let clock = WallClock()
        let model = makeModel("wordless", clock: clock)
        model.removesTranscribedAudio = true
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }

        let heardNothing = try await land(model, audio: audio, transcript: Transcript(segments: [], language: "en", modelName: "stub"))
        let blank = try await land(model, audio: audio, transcript: words("   "))
        let scheduled = model.pendingAudioRemovals
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(scheduled.isEmpty)
        #expect(audioFiles(in: heardNothing) == ["audio.m4a"])
        #expect(audioFiles(in: blank) == ["audio.m4a"])
    }

    @Test("a mic track the take couldn't fold in, or one handed to the entry later, keeps the entry's audio, even while it is on its way")
    func micTrackKeepsAudio() async throws {
        let clock = WallClock()
        let model = makeModel("mic", clock: clock)
        model.removesTranscribedAudio = true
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
        let unfoldedScheduled = model.pendingAudioRemovals[saved.id] != nil

        let later = try await land(model, audio: try makeAudio(in: folder))
        let scheduledBeforeTheMic = model.pendingAudioRemovals[later.id] != nil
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
        model.removesTranscribedAudio = true
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }

        let rerun = try await land(model, audio: audio)
        let scheduledFirst = model.pendingAudioRemovals[rerun.id] != nil
        _ = try await model.land(.rerun(of: rerun.id, transcript: words("again"), clearingNotes: [:])).value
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
        let scheduled = model.pendingAudioRemovals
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
        model.removesTranscribedAudio = true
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
        let scheduledWhileTheOtherRuns = model.pendingAudioRemovals[live.id] != nil
        model.endLandingSteps(of: live.id)
        _ = try await model.land(try await fullPass("second pass")).value
        await model.awaitLandingSteps()
        let scheduledOnceAlone = model.pendingAudioRemovals[live.id] != nil

        let other = try await land(model, audio: audio, kind: .liveTake, source: .systemAudio, mayRemoveAudio: false)
        var otherPass = RunLanding.livePass(of: other.id, transcript: words("pass"), expecting: try await model.library.edits(of: other.id))
        otherPass.mayRemoveAudio = true
        let passing = model.land(otherPass)
        let rerunning = model.land(.rerun(of: other.id, transcript: words("again"), clearingNotes: [:]))
        _ = try? await passing.value
        _ = try await rerunning.value
        await waitUntil { model.entriesFinishingLanding[other.id] == nil }
        await model.awaitLandingSteps()
        let scheduledWithARerun = model.pendingAudioRemovals[other.id] != nil

        let rerunFirst = try await land(model, audio: audio, kind: .liveTake, source: .systemAudio, mayRemoveAudio: false)
        _ = try await model.land(.rerun(of: rerunFirst.id, transcript: words("again"), clearingNotes: [:])).value
        await model.awaitLandingSteps()
        var passAfter = RunLanding.livePass(
            of: rerunFirst.id, transcript: words("pass"), expecting: try await model.library.edits(of: rerunFirst.id)
        )
        passAfter.mayRemoveAudio = true
        _ = try await model.land(passAfter).value
        await model.awaitLandingSteps()
        let scheduledAfterARerun = model.pendingAudioRemovals[rerunFirst.id] != nil

        #expect(!scheduledWhileTheOtherRuns)
        #expect(scheduledOnceAlone)
        #expect(!scheduledWithARerun)
        #expect(!scheduledAfterARerun)
    }

    @Test("an entry playing when its day is over keeps its audio until a later look finds it stopped; a pause deletes nothing")
    func playingWaitsAndAPauseDeletesNothing() async throws {
        let clock = WallClock()
        let model = makeModel("playing", clock: clock)
        model.removesTranscribedAudio = true
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await land(model, audio: audio)
        _ = try await model.openEntry(entry.id)

        model.playback.isPlaying = true
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)
        let whilePlaying = audioFiles(in: entry)
        let stillWaiting = model.pendingAudioRemovals[entry.id] != nil
        model.playback.isPlaying = false
        await settle()
        let afterThePause = audioFiles(in: entry)
        await model.sweepAudioRemovals()

        #expect(whilePlaying == ["audio.m4a"])
        #expect(stillWaiting)
        #expect(afterThePause == ["audio.m4a"])
        #expect(audioFiles(in: entry).isEmpty)
    }

    @Test("a transcript moved to Recently Deleted keeps its audio, after it is restored too")
    func recentlyDeletedKeepsAudio() async throws {
        let clock = WallClock()
        let model = makeModel("trash", clock: clock)
        model.removesTranscribedAudio = true
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let entry = try await land(model, audio: audio)
        let scheduled = model.pendingAudioRemovals[entry.id] != nil

        model.deleteEntry(entry.id)
        await waitUntil { model.pendingAudioRemovals[entry.id] == nil }
        model.restoreEntry(entry.id)
        await waitUntil { await model.library.list().contains { $0.id == entry.id } }
        await model.refreshLibraryAndWait()
        await sweep(model, at: clock.now.addingTimeInterval(2 * Self.day), clock: clock)

        #expect(scheduled)
        #expect(audioFiles(in: entry) == ["audio.m4a"])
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
        let sampleRate = 16_000, frames = 4_800
        var data = Data()
        func ascii(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func le32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func le16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        ascii("RIFF"); le32(UInt32(36 + frames * 2)); ascii("WAVE")
        ascii("fmt "); le32(16); le16(1); le16(1); le32(UInt32(sampleRate)); le32(UInt32(sampleRate * 2)); le16(2); le16(16)
        ascii("data"); le32(UInt32(frames * 2))
        data.append(Data(count: frames * 2))
        return data
    }
}
