import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Audio removal on its own")
struct AudioRemovalControllerTests {

    @MainActor
    final class WallClock {
        var now = Date(timeIntervalSinceReferenceDate: 820_000_000)
    }

    @MainActor
    final class FakeHost: AudioRemovalHost {
        var selectedEntryID: LibraryEntry.ID?
        var libraryRefreshTask: Task<Void, Never>?
        var entries: [LibraryEntry.ID: LibraryEntry] = [:]
        var pendingTranscriptSaveTask: Task<Void, Never>?
        var playing: Set<LibraryEntry.ID> = []
        private(set) var removed: [LibraryEntry.ID] = []
        var entriesFinishingLanding: [LibraryEntry.ID: Int] = [:]
        var micTrackRecords: [LibraryEntry.ID: MicTrackRecord] = [:]
        var micTrackFolds: Task<Void, Never>?
        var micTracksArriving: [LibraryEntry.ID: Int] = [:]

        func libraryEntry(id: LibraryEntry.ID) -> LibraryEntry? { entries[id] }
        func landLibraryEntry(_ entry: LibraryEntry) { entries[entry.id] = entry }
        func entryAudioIsBusy(_ id: LibraryEntry.ID, holdingSwap: Bool) -> Bool { false }
        func entryAudioIsPlaying(_ id: LibraryEntry.ID) -> Bool { playing.contains(id) }
        func entryIsOpen(_ id: LibraryEntry.ID) -> Bool { selectedEntryID == id }
        func removeAudio(of id: LibraryEntry.ID, flushing: Bool) async -> String? {
            removed.append(id)
            return nil
        }
        func warn(_ message: String, title: WarningTitle) {}
        func awaitTrimSettling() async {}
    }

    private func makeController(clock: WallClock) -> (AudioRemovalController, LibraryStore) {
        let library = LibraryStore(libraryURL: makeTempLibraryURL("arc"), mirrorsToSpotlight: false)
        let defaults = temporaryDefaults()
        let settings = UserSettings(defaults: defaults)
        settings.removesTranscribedAudio = true
        let controller = AudioRemovalController(
            library: library, settings: settings, defaults: defaults, clock: ContinuousClock(), standIns: .init(now: { clock.now })
        )
        return (controller, library)
    }

    private func land(_ controller: AudioRemovalController, in library: LibraryStore, host: FakeHost?) async throws -> LibraryEntry {
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("parola-arc-\(UUID().uuidString).m4a")
        try Data(repeating: 7, count: 4096).write(to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }
        let transcript = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "kept words")], language: "en", modelName: "stub")
        let entry = try await library.add(transcript: transcript, audioSource: audio)
        host?.entries[entry.id] = entry
        controller.entryLanded(entry.id)
        let landing = RunLanding(kind: .file, transcript: transcript, audioSource: audio, source: .file, title: "Weekly sync", mayRemoveAudio: true)
        await controller.settleAudio(of: entry, after: landing, exportsWrote: true)
        return entry
    }

    @Test("Keep Audio drops the removal, here and in the list on disk")
    func keepDropsTheRemovalAndSaves() async throws {
        let (controller, library) = makeController(clock: WallClock())
        let host = FakeHost()
        controller.connect(to: host)
        let entry = try await land(controller, in: library, host: host)
        _ = try #require(controller.pendingAudioRemovals[entry.id])

        controller.keepAudio(of: entry.id)
        let listed = try JSONDecoder().decode([PendingAudioRemoval].self, from: Data(contentsOf: controller.audioRemovalsFileURL))

        #expect(controller.pendingAudioRemovals.isEmpty)
        #expect(controller.entriesKeepingAudio.contains(entry.id))
        #expect(listed.isEmpty)
        withExtendedLifetime(host) {}
    }

    @Test("an entry playing when its day is over waits, and its audio goes once it stops")
    func playingEntryWaits() async throws {
        let clock = WallClock()
        let (controller, library) = makeController(clock: clock)
        let host = FakeHost()
        controller.connect(to: host)
        let entry = try await land(controller, in: library, host: host)
        let row = try #require(controller.pendingAudioRemovals[entry.id])

        host.playing = [entry.id]
        clock.now = row.dueAt
        await controller.sweepAudioRemovals()
        let removedWhilePlaying = host.removed
        let waitedWhilePlaying = controller.pendingAudioRemovals[entry.id] == row
        host.playing = []
        await controller.sweepAudioRemovals()

        #expect(removedWhilePlaying.isEmpty)
        #expect(waitedWhilePlaying)
        #expect(host.removed == [entry.id])
        #expect(controller.pendingAudioRemovals.isEmpty)
        withExtendedLifetime(host) {}
    }

    @Test("once its host is gone, a landing schedules nothing and a sweep removes nothing")
    func goneHostDoesNothing() async throws {
        let clock = WallClock()
        let (controller, library) = makeController(clock: clock)
        var host: FakeHost? = FakeHost()
        controller.connect(to: try #require(host))
        let scheduled = try await land(controller, in: library, host: host)
        let row = try #require(controller.pendingAudioRemovals[scheduled.id])
        withExtendedLifetime(host) {}
        weak let goneHost = host
        host = nil

        let unscheduled = try await land(controller, in: library, host: nil)
        clock.now = row.dueAt
        await controller.sweepAudioRemovals()

        #expect(goneHost == nil)
        #expect(controller.pendingAudioRemovals[unscheduled.id] == nil)
        #expect(controller.pendingAudioRemovals[scheduled.id] == row)
    }

    @Test("a look ahead sweeps as if later and leaves the clock as it was")
    func lookAheadLeavesTheClock() async throws {
        let clock = WallClock()
        let (controller, library) = makeController(clock: clock)
        let host = FakeHost()
        controller.connect(to: host)
        let entry = try await land(controller, in: library, host: host)

        await controller.sweepAudioRemovals(lookingAhead: AudioRemovalController.audioRemovalGrace - 60)
        let removedAMinuteBefore = host.removed
        await controller.sweepAudioRemovals(lookingAhead: AudioRemovalController.audioRemovalGrace)

        #expect(removedAMinuteBefore.isEmpty)
        #expect(host.removed == [entry.id])
        #expect(controller.now() == clock.now, "the look leaves the clock as it was")
        withExtendedLifetime(host) {}
    }
}
