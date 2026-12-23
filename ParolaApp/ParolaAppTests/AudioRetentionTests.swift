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

    private func makeModel(_ label: String, clock: WallClock, library: URL? = nil, defaults: UserDefaults? = nil) -> AppModel {
        AppModel(bootstrap: AppBootstrap(
            mode: .test, library: library ?? makeTempLibraryURL("retention-\(label)"), defaultsOverride: defaults ?? temporaryDefaults(),
            sideEffects: [], filePicker: TestFilePicker(), enabledFeaturesOverride: Set(ParolaFeature.allCases),
            audioRemovalStandIns: .init(now: { clock.now })
        ))
    }

    private func words(until end: Double = 9, of seconds: Double = 10) -> Transcript {
        var transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: end, text: "kept words")], language: "en", modelName: "stub"
        )
        transcript.durationSeconds = seconds
        return transcript
    }

    private func add(_ model: AppModel, _ title: String = "Weekly sync", transcript: Transcript? = nil) async throws -> LibraryEntry {
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("parola-retention-\(UUID().uuidString).m4a")
        try Data(repeating: 7, count: 4096).write(to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }
        return try await model.library.add(transcript: transcript ?? words(), audioSource: audio, title: title)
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
        await model.audioRemoval.setAudioRetention(days: days)?.value
        await model.audioRemoval.confirmAudioRetention()?.value
    }

    @Test("nothing goes before the first yes: a choice lists what would go, Not Now leaves the setting off, and no other way in turns it on")
    func nothingBeforeTheFirstYes() async throws {
        let clock = WallClock()
        let model = makeModel("first", clock: clock)
        let removal = model.audioRemoval
        let entry = try await add(model)
        await model.refreshLibraryAndWait()
        clock.now += 40 * Self.day

        await removal.setAudioRetention(days: 30)?.value
        let listed = removal.retentionAsk?.recordings.map(\.id)
        let daysWhileAsking = removal.audioRetentionDays
        await removal.lookForOldAudio()
        let audioWhileAsking = hasAudio(entry)
        removal.declineAudioRetention()
        await removal.lookForOldAudio()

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
        await removal.lookForOldAudio()
        await removal.sweepAudioRemovals(lookingAhead: 400 * Self.day)
        #expect(removal.audioRetentionDays == 0)
        #expect(removal.retentionAsk?.origin == .look)
        #expect(hasAudio(entry))
        removal.declineAudioRetention()
        #expect(model.settings.audioRetentionDays == 0)

        await agree(model, to: 30)
        #expect(removal.audioRetentionDays == 30)
        #expect(!hasAudio(entry))
        #expect(try await model.library.load(entry.id).document.transcript.text == "kept words")
    }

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
        try await library.setKeepsAudio(true, for: kept.id)
        let wordless = try await add(model, "wordless", transcript: Transcript(segments: [], language: "", modelName: ""))
        let cutShort = try await add(model, "cut short", transcript: words(until: 60, of: 3600))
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
        await model.audioRemoval.lookForOldAudio()

        #expect(model.audioRemoval.retentionAsk == nil, "every one of these was foreseen")
        #expect(!hasAudio(ordinary))
        for entry in [pinned, favorite, kept, wordless, cutShort, trashed, trimmed, original, linked, read, open] {
            #expect(hasAudio(entry), "\(entry.title) lost its audio")
        }

        try reader.close()
        clock.now += 1.1 * Self.day
        await model.audioRemoval.lookForOldAudio()
        #expect(!hasAudio(read), "it only waited for its reader")
        #expect(hasAudio(open))
    }

    @Test("a clock a year ahead, or many more recordings than the last look foresaw, asks and takes nothing")
    func jumpedClockAsks() async throws {
        let clock = WallClock()
        let model = makeModel("jump", clock: clock)
        let entry = try await add(model)
        await model.refreshLibraryAndWait()
        await agree(model, to: 30)
        let start = clock.now

        clock.now = start + 365 * Self.day
        await model.audioRemoval.lookForOldAudio()
        let askedAbout = model.audioRemoval.retentionAsk?.recordings.map(\.id)
        #expect(askedAbout == [entry.id])
        #expect(hasAudio(entry))
        model.audioRemoval.declineAudioRetention()
        #expect(model.audioRemoval.audioRetentionDays == 0)

        clock.now = start + 20 * Self.day
        var many = [entry]
        for _ in 0...AudioRetention.unforeseenLimit { many.append(try await add(model)) }
        await model.refreshLibraryAndWait()
        await agree(model, to: 30)
        clock.now = start + 31 * Self.day
        await model.audioRemoval.lookForOldAudio()
        #expect(model.audioRemoval.retentionAsk?.recordings.count == many.count)
        for entry in many { #expect(hasAudio(entry)) }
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
        #expect(next.audioRemoval.audioRetentionDays == 30, "the yes outlives a launch")
        await next.audioRemoval.lookForOldAudio()

        #expect(!hasAudio(whole))
        #expect(hasAudio(torn))
        #expect(try await next.library.load(marked.id).document.transcript.text == "kept words")
    }

    @Test("audio put back from a backup starts its days anew")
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
        await model.audioRemoval.lookForOldAudio()

        #expect(hasAudio(entry))
        #expect(model.audioRemoval.retentionAsk == nil)
    }

    @Test("fewer days ask again and leave the longer time in force until the answer; more days don't ask")
    func shorterAsksAgain() async throws {
        let clock = WallClock()
        let model = makeModel("shorter", clock: clock)
        let removal = model.audioRemoval
        let entry = try await add(model)
        await model.refreshLibraryAndWait()
        await agree(model, to: 90)
        clock.now += 40 * Self.day

        await removal.setAudioRetention(days: 365)?.value
        #expect(removal.audioRetentionDays == 365)
        await removal.setAudioRetention(days: 30)?.value
        #expect(removal.audioRetentionDays == 365)
        #expect(removal.retentionAsk?.recordings.map(\.id) == [entry.id])
        #expect(hasAudio(entry))
        removal.declineAudioRetention()
        #expect(removal.audioRetentionDays == 365)
    }
}
