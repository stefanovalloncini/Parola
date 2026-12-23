import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// Delete audio after: what may go, what must stay, and what has to be asked first.
@MainActor
@Suite("Audio deleted by age", .serialized)
struct AudioRetentionTests {

    @MainActor
    final class WallClock {
        var now = Date()
    }

    private static let day: TimeInterval = 24 * 60 * 60
    private static let whisper = "openai_whisper-large-v3_turbo"
    private static let parakeet = "nvidia_parakeet-tdt-0.6b-v3"
    private static let tenSeconds = AudioRetention.Measured(seconds: 10, audioTracks: 1)

    private func makeModel(
        _ label: String, clock: WallClock, library: URL? = nil, defaults: UserDefaults? = nil, measured: AudioRetention.Measured? = Self.tenSeconds
    ) -> AppModel {
        let model = AppModel(bootstrap: AppBootstrap(
            mode: .test, library: library ?? makeTempLibraryURL("retention-\(label)"), defaultsOverride: defaults ?? temporaryDefaults(),
            sideEffects: [], filePicker: TestFilePicker(), enabledFeaturesOverride: Set(ParolaFeature.allCases),
            audioRemovalStandIns: .init(now: { clock.now }, measure: { _ in measured })
        ))
        model.settings.playSoundWhenFinished = false
        model.cardMetadataOperation = { _ in CardMetadata(title: "Titled", summary: "Summed up.") }
        model.sweptFolders = { [] }
        return model
    }

    /// Ten seconds of words from a Whisper file run, which could have translated them.
    private func words(until end: Double = 9.5, model: String = Self.whisper, ran: Double? = 4) -> Transcript {
        var transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: end, text: "kept words")], language: "it", modelName: model
        )
        transcript.durationSeconds = 10
        transcript.transcriptionSeconds = ran
        return transcript
    }

    private func makeAudio() throws -> URL {
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("parola-retention-\(UUID().uuidString).m4a")
        try Data(repeating: 7, count: 4096).write(to: audio)
        return audio
    }

    private func add(
        _ model: AppModel, _ title: String = "Weekly sync", transcript: Transcript? = nil, source: EntrySource = .file, isFull: Bool = true
    ) async throws -> LibraryEntry {
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        return try await model.library.add(
            transcript: transcript ?? words(), audioSource: audio, title: title, source: source, isFullTranscription: isFull
        )
    }

    private func reload(_ model: AppModel) async {
        await model.library.dropCaches()
        await model.refreshLibraryAndWait()
    }

    private func hasAudio(_ entry: LibraryEntry) -> Bool {
        FileManager.default.fileExists(atPath: entry.bundleURL.appendingPathComponent("audio.m4a").path)
    }

    /// Picks the days and presses Delete Audio.
    private func agree(_ model: AppModel, to days: Int) async {
        await model.audioRemoval.retention.choose(days: days)?.value
        await model.audioRemoval.retention.agree()?.value
    }

    // MARK: - The question

    @Test("nothing goes before the first yes: a choice lists what would go, Not Now leaves the setting off, and no other way in turns it on")
    func nothingBeforeTheFirstYes() async throws {
        let clock = WallClock()
        let model = makeModel("first", clock: clock)
        let retention = model.audioRemoval.retention
        let entry = try await add(model)
        await model.refreshLibraryAndWait()
        clock.now += 40 * Self.day

        await retention.choose(days: 30)?.value
        let listed = retention.ask?.recordings.map(\.id)
        let daysWhileAsking = retention.days
        await retention.look()
        let audioWhileAsking = hasAudio(entry)
        retention.decline()
        await retention.look()

        #expect(listed == [entry.id])
        #expect(daysWhileAsking == 0)
        #expect(audioWhileAsking)
        #expect(model.settings.audioRetentionDays == 0)
        #expect(hasAudio(entry))

        let restored = temporaryDefaults()
        SettingsExportService.apply(["audioRetentionDays": 30], defaults: restored)
        #expect(restored.object(forKey: "audioRetentionDays") == nil)
        #expect(!ParolaAutomationServer.writableSettingKeys.contains("audioRetentionDays"))

        // The days arrive some other way, such as a managed preference.
        model.settings.audioRetentionDays = 30
        await retention.look()
        await model.audioRemoval.sweepAudioRemovals(lookingAhead: 400 * Self.day)
        #expect(retention.days == 0)
        #expect(retention.ask?.reason == .notAgreed)
        #expect(hasAudio(entry))
        retention.decline()
        #expect(model.settings.audioRetentionDays == 0)

        await agree(model, to: 30)
        #expect(retention.days == 30)
        #expect(!hasAudio(entry))
        #expect(try await model.library.load(entry.id).document.transcript.text == "kept words")
    }

    @Test("a clock a year ahead, or one recording the last look didn't foresee, asks and takes nothing")
    func whatWasNotForeseenAsks() async throws {
        let clock = WallClock()
        let model = makeModel("jump", clock: clock)
        let retention = model.audioRemoval.retention
        let entry = try await add(model)
        await model.refreshLibraryAndWait()
        await agree(model, to: 30)
        let start = clock.now

        clock.now = start + 365 * Self.day
        await retention.look()
        let askedAfterAYear = retention.ask?.recordings.map(\.id)
        #expect(askedAfterAYear == [entry.id])
        #expect(retention.ask?.reason == .unforeseen)
        #expect(hasAudio(entry))
        retention.decline()
        #expect(retention.days == 0)

        clock.now = start + 20 * Self.day
        await agree(model, to: 30)
        clock.now = start + 31 * Self.day
        await retention.look()
        #expect(retention.ask?.recordings.map(\.id) == [entry.id])
        #expect(hasAudio(entry))
    }

    @Test("fewer days ask again and leave the longer time in force until the answer; more days don't ask")
    func shorterAsksAgain() async throws {
        let clock = WallClock()
        let model = makeModel("shorter", clock: clock)
        let retention = model.audioRemoval.retention
        let entry = try await add(model)
        await model.refreshLibraryAndWait()
        await agree(model, to: 90)
        clock.now += 40 * Self.day

        await retention.choose(days: 365)?.value
        #expect(retention.days == 365)
        #expect(retention.ask == nil)
        await retention.choose(days: 30)?.value
        #expect(retention.days == 365)
        #expect(retention.ask?.recordings.map(\.id) == [entry.id])
        #expect(hasAudio(entry))
        retention.decline()
        #expect(retention.days == 365)
    }

    // MARK: - Proof

    @Test("only a landing whose whole transcript was finished marks its entry; a run again marks it too, and a translated or partial one takes the mark away")
    func onlyAWholeLandingMarks() async throws {
        let model = makeModel("mark", clock: WallClock())
        func land(_ landing: RunLanding) async throws -> Bool {
            let entry = try await model.land(landing).value
            await model.awaitLandingSteps()
            return entry.isFullyTranscribed
        }
        let audio = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audio) }
        let whole = try await land(RunLanding(kind: .file, transcript: words(), audioSource: audio, mayRemoveAudio: true))
        let recovered = try await land(RunLanding(kind: .recording, transcript: words(ran: nil), audioSource: audio, source: .microphone))
        let live = try await land(RunLanding(kind: .liveTake, transcript: words(ran: nil), audioSource: audio, source: .systemAudio))
        var lossy = words()
        lossy.skippedAudio = SkippedAudio(seconds: 28, places: 1)
        let lostAChunk = try await land(RunLanding(kind: .file, transcript: lossy, audioSource: audio, mayRemoveAudio: true))
        var trusted = words()
        trusted.isLanguageConfirmed = false
        let tookTheLanguageOnTrust = try await land(RunLanding(kind: .file, transcript: trusted, audioSource: audio, mayRemoveAudio: true))
        let entry = try await add(model, isFull: false)
        await model.refreshLibraryAndWait()
        func again(_ transcript: Transcript, transcribed: Bool) async throws -> Bool {
            var landing = RunLanding.rerun(of: entry.id, transcript: transcript)
            landing.noteTranscribedAgain(transcribed)
            _ = try await land(landing)
            return try await model.library.load(entry.id).entry.isFullyTranscribed
        }
        var picked = words()
        picked.audioTrack = 2
        let runAgain = try await again(words(), transcribed: true)
        let translatedAgain = try await again(words(), transcribed: false)
        let runOnceMore = try await again(words(), transcribed: true)
        let oneTrackAgain = try await again(picked, transcribed: true)

        #expect(whole)
        #expect(!recovered)
        #expect(!live)
        #expect(!lostAChunk)
        #expect(!tookTheLanguageOnTrust)
        #expect(runAgain)
        #expect(!translatedAgain)
        #expect(runOnceMore)
        #expect(!oneTrackAgain)
    }

    @Test("an entry without proof keeps its audio: live words, a recovered take, a translation, one track, a late track, lines cut out, any older run")
    func unprovedKeepsAudio() async throws {
        let clock = WallClock()
        let model = makeModel("proof", clock: clock)
        let ordinary = try await add(model, "marked")
        let oldFile = try await add(model, "a run from before the mark", transcript: words(model: Self.parakeet), isFull: false)
        let live = try await add(model, "live words", transcript: words(ran: nil), source: .systemAudio, isFull: false)
        let recovered = try await add(model, "recovered", transcript: words(model: Self.parakeet, ran: nil), source: .microphone, isFull: false)
        let translated = try await add(model, "maybe translated", isFull: false)
        var picked = words(model: Self.parakeet)
        picked.audioTrack = 2
        let oneTrack = try await add(model, "one track", transcript: picked)
        let lateTrack = try await add(model, "late track", source: .systemAudio)
        try await model.library.replaceAudio(of: lateTrack.id, with: try makeAudio())
        let oldMeeting = try await add(model, "old meeting", transcript: words(model: Self.parakeet), source: .systemAudio, isFull: false)
        let cutShort = try await add(model, "stops halfway", transcript: words(until: 5))
        let cutDown = try await add(model, "cut down to its last line")
        var lastLine = words()
        lastLine.segments[0].text = "words"
        try await model.library.updateTranscript(lastLine, for: cutDown.id)
        await model.refreshLibraryAndWait()
        clock.now += 40 * Self.day

        await model.audioRemoval.retention.choose(days: 30)?.value
        let listed = Set(model.audioRemoval.retention.ask?.recordings.map(\.id) ?? [])
        await model.audioRemoval.retention.agree()?.value

        #expect(listed == [ordinary.id], "the sheet lists only what goes")
        #expect(!hasAudio(ordinary))
        for entry in [oldFile, live, recovered, translated, oneTrack, lateTrack, oldMeeting, cutShort, cutDown] {
            #expect(hasAudio(entry), "\(entry.title) lost its audio")
        }
    }

    @Test("the end of the file counts: a tenth may be missing, five minutes at most, and a second audio track keeps it")
    func endOfTheFileCounts() async throws {
        func reaches(_ end: Double, of seconds: Double, tracks: Int = 1) -> Bool {
            AudioRetention.reachesTheEnd(words(until: end), of: .init(seconds: seconds, audioTracks: tracks))
        }
        #expect(reaches(91, of: 100))
        #expect(!reaches(89, of: 100))
        #expect(reaches(10_800 - 299, of: 10_800))
        #expect(!reaches(10_800 - 301, of: 10_800))
        #expect(!reaches(100, of: 100, tracks: 2))
        #expect(!reaches(100, of: 100, tracks: 0))

        let wav = try makeTakeWAV("retention", seconds: 2)
        defer { try? FileManager.default.removeItem(at: wav) }
        let measured = try #require(await AudioRetentionController.measured(wav))
        #expect(abs(measured.seconds - 2) < 0.1)
        #expect(measured.audioTracks == 1)
    }

    // MARK: - What stays

    @Test("a look takes an old recording and leaves every kind that must stay")
    func everyKindThatStays() async throws {
        let clock = WallClock()
        let model = makeModel("kinds", clock: clock)
        let library = model.library
        let ordinary = try await add(model, "ordinary")
        let pinned = try await add(model, "pinned")
        try await library.setPinned(true, for: pinned.id)
        let favorite = try await add(model, "favorite")
        try await library.setFavoriteSegments([0], for: favorite.id)
        let kept = try await add(model, "kept")
        try await library.setKeepsAudio(true, for: [kept.id])
        let wordless = try await add(model, "wordless", transcript: Transcript(segments: [], language: "", modelName: ""))
        let trashed = try await add(model, "trashed")
        try await library.delete(trashed.id)
        let trimmed = try await add(model, "trimmed")
        let original = try await add(model, "the original of the trimmed one")
        try ParolaDocument.updateManifest(at: original.bundleURL) {
            $0.deletedAt = Date()
            $0.replacedBy = ReplacedContent(entryID: trimmed.id, contentID: UUID(), kind: .beforeTrim, committed: true)
        }
        let linked = try await add(model, "linked")
        let linkedAudio = linked.bundleURL.appendingPathComponent("audio.m4a")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("parola-outside-\(UUID().uuidString).m4a")
        try FileManager.default.moveItem(at: linkedAudio, to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: linkedAudio, withDestinationURL: outside)
        let read = try await add(model, "read elsewhere")
        let reader = try FileHandle(forReadingFrom: read.bundleURL.appendingPathComponent("audio.m4a"))
        let open = try await add(model, "open")
        await reload(model)
        _ = try await model.openEntry(open.id)

        clock.now += 29.5 * Self.day
        await agree(model, to: 30)
        #expect(hasAudio(ordinary), "not 30 days old yet")
        clock.now += 1.1 * Self.day
        await model.audioRemoval.retention.look()

        #expect(model.audioRemoval.retention.ask == nil, "every one of these was foreseen")
        #expect(!hasAudio(ordinary))
        for entry in [pinned, favorite, kept, wordless, trashed, trimmed, original, linked, read, open] {
            #expect(hasAudio(entry), "\(entry.title) lost its audio")
        }

        try reader.close()
        clock.now += 1.1 * Self.day
        await model.audioRemoval.retention.look()
        #expect(!hasAudio(read), "it only waited for its reader")
        #expect(hasAudio(open))
    }

    @Test("a check that can't answer keeps the audio: a file that can't be measured, a list of kept audio that can't be read")
    func unansweredChecksKeepAudio() async throws {
        let clock = WallClock()
        let unmeasured = makeModel("unmeasured", clock: clock, measured: nil)
        let entry = try await add(unmeasured)
        await unmeasured.refreshLibraryAndWait()
        clock.now += 40 * Self.day
        await agree(unmeasured, to: 30)
        #expect(unmeasured.audioRemoval.retention.days == 30)
        #expect(hasAudio(entry))

        let model = makeModel("unlisted", clock: clock)
        let recent = try await add(model)
        await model.refreshLibraryAndWait()
        clock.now = recent.addedAt + 29.5 * Self.day
        await agree(model, to: 30)
        try Data("[ half a list".utf8).write(to: model.library.libraryURL.appendingPathComponent("audio-kept.json"))
        clock.now += 1.1 * Self.day
        await model.audioRemoval.retention.look()
        #expect(hasAudio(recent))
        #expect(model.audioRemoval.retention.ask == nil)
    }

    @Test("Keep Audio is in the library before a quit goes on, and holds in the next launch")
    func keepAudioOutlivesAQuit() async throws {
        let clock = WallClock()
        let folder = makeTempLibraryURL("retention-keep")
        let defaults = temporaryDefaults()
        let first = makeModel("keep", clock: clock, library: folder, defaults: defaults)
        let kept = try await add(first, "kept")
        let ordinary = try await add(first, "ordinary")
        await first.refreshLibraryAndWait()
        clock.now += 29.5 * Self.day
        await agree(first, to: 30)
        first.audioRemoval.setKeepsAudio(true, for: [kept.id])
        await QuitFlush(model: first, flushDiagnostics: nil).run()
        let listed = await LibraryStore(libraryURL: folder, extraIndexer: nil).keptAudio()

        clock.now += 1.1 * Self.day
        let next = makeModel("keep", clock: clock, library: folder, defaults: defaults)
        await next.refreshLibraryAndWait()
        await next.audioRemoval.retention.look()

        #expect(listed == [kept.id])
        #expect(hasAudio(kept))
        #expect(!hasAudio(ordinary))
    }

    // MARK: - Backups and crashes

    @Test("a library put back from a backup asks again before its audio goes a second time, and so does one whose agreement is gone")
    func restoredLibraryAsksAgain() async throws {
        let clock = WallClock()
        let folder = makeTempLibraryURL("retention-restored")
        let defaults = temporaryDefaults()
        let first = makeModel("restored", clock: clock, library: folder, defaults: defaults)
        let entry = try await add(first)
        await first.refreshLibraryAndWait()
        clock.now += 29.5 * Self.day
        await agree(first, to: 30)
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent("parola-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.copyItem(at: folder, to: backup)
        defer { try? FileManager.default.removeItem(at: backup) }
        clock.now += 1.1 * Self.day
        await first.audioRemoval.retention.look()
        #expect(!hasAudio(entry))

        // The next launch opens the copy, as if it had been put back in the library's place.
        clock.now += 1.1 * Self.day
        let next = makeModel("restored", clock: clock, library: backup, defaults: defaults)
        await next.refreshLibraryAndWait()
        let restored = try #require(next.libraryEntry(id: entry.id))
        await next.audioRemoval.retention.look()
        #expect(hasAudio(restored))
        #expect(next.audioRemoval.retention.ask?.reason == .notAgreed)
        #expect(next.audioRemoval.retention.ask?.recordings.map(\.id) == [entry.id])

        try FileManager.default.removeItem(at: next.audioRemoval.retention.agreementURL)
        let last = makeModel("restored", clock: clock, library: backup, defaults: defaults)
        await last.refreshLibraryAndWait()
        await last.audioRemoval.retention.look()
        #expect(hasAudio(restored))
        #expect(last.audioRemoval.retention.ask?.reason == .notAgreed)
    }

    @Test("one entry put back from a backup starts its days anew")
    func restoredAudioStartsAnew() async throws {
        let clock = WallClock()
        let model = makeModel("backup", clock: clock)
        let entry = try await add(model)
        await model.refreshLibraryAndWait()
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent("parola-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.copyItem(at: entry.bundleURL, to: backup)
        defer { try? FileManager.default.removeItem(at: backup) }
        clock.now += 40 * Self.day
        await agree(model, to: 30)
        #expect(!hasAudio(entry))

        try FileManager.default.removeItem(at: entry.bundleURL)
        try FileManager.default.copyItem(at: backup, to: entry.bundleURL)
        await reload(model)
        clock.now += 1.1 * Self.day
        await model.audioRemoval.retention.look()

        #expect(hasAudio(entry))
        #expect(model.audioRemoval.retention.ask == nil)
    }

    @Test("after a crash the next launch takes only what is whole: a transcript cut short keeps its audio, one already marked keeps its words")
    func crashBetweenTranscriptAndAudio() async throws {
        let clock = WallClock()
        let folder = makeTempLibraryURL("retention-crash")
        let defaults = temporaryDefaults()
        let first = makeModel("crash", clock: clock, library: folder, defaults: defaults)
        let whole = try await add(first, "whole")
        let torn = try await add(first, "torn")
        let marked = try await add(first, "marked")
        await first.refreshLibraryAndWait()
        clock.now += 29.5 * Self.day
        await agree(first, to: 30)
        try Data("{ half a transcript".utf8).write(to: torn.bundleURL.appendingPathComponent("transcript.json"))
        try ParolaDocument.updateManifest(at: marked.bundleURL) {
            $0.audioDeletedAt = clock.now
            $0.audioFilename = nil
        }

        clock.now += 1.1 * Self.day
        let next = makeModel("crash", clock: clock, library: folder, defaults: defaults)
        await next.refreshLibraryAndWait()
        await next.audioRemoval.retention.look()

        #expect(next.audioRemoval.retention.days == 30, "the yes outlives a launch")
        #expect(!hasAudio(whole))
        #expect(hasAudio(torn))
        #expect(try await next.library.load(marked.id).document.transcript.text == "kept words")
    }
}
