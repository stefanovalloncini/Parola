import Foundation
import MediaPlayer
import Testing
import ParolaCore
import ParolaSpeech
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Now Playing owner")
struct NowPlayingOwnerTests {
    @Test("the one that plays holds the keys, a paused one never takes them back, and nothing is published with nothing playing")
    func ownerSwitches() {
        let system = RecordingNowPlaying()
        let owner = NowPlayingOwner(system: system)
        let reading = owner.lane()
        let transcript = owner.lane()
        var heard: [String] = []
        reading.onCommand = { _ in heard.append("reading"); return .success }
        transcript.onCommand = { _ in heard.append("transcript"); return .success }
        let clock = NowPlayingClock(elapsed: 3, duration: 60, rate: 1)

        #expect(system.fire(.toggle) == .noActionableNowPlayingItem)
        reading.publish(title: "Reading", unitIndex: 0, unitCount: 2, isPlaying: true)
        transcript.publish(title: "Weekly", clock: clock, isPlaying: false)
        system.fire(.toggle)
        #expect(heard == ["reading"])
        #expect(system.clocks.isEmpty)

        transcript.publish(title: "Weekly", clock: clock, isPlaying: true)
        reading.publish(title: "Reading", unitIndex: 1, unitCount: 2, isPlaying: true)
        system.fire(.next)
        #expect(heard == ["reading", "reading"])

        transcript.publish(title: "Weekly", clock: clock, isPlaying: true)
        system.fire(.next)
        #expect(heard == ["reading", "reading", "transcript"])
        #expect(system.clocks.last?.title == "Weekly")
        #expect(system.lastWasClock)

        transcript.withdraw()
        #expect(system.isPublished)
        #expect(system.publications.last?.unitIndex == 1)
        #expect(!system.lastWasClock)
        system.fire(.toggle)
        #expect(heard == ["reading", "reading", "transcript", "reading"])

        reading.withdraw()
        #expect(!system.isPublished)
        #expect(system.fire(.toggle) == .noActionableNowPlayingItem)
    }

    @Test("a reader that yields to a take leaves a paused transcript unpublished, so the keys go back to the system")
    func yieldLeavesPausedTranscriptOut() {
        let system = RecordingNowPlaying()
        let owner = NowPlayingOwner(system: system)
        let reading = owner.lane()
        let transcript = owner.lane()
        let clock = NowPlayingClock(elapsed: 3, duration: 60, rate: 0)
        transcript.publish(title: "Weekly", clock: clock, isPlaying: true)
        transcript.publish(title: "Weekly", clock: clock, isPlaying: false)
        reading.publish(title: "Reading", unitIndex: 0, unitCount: 2, isPlaying: true)
        let clocksBefore = system.clocks.count

        reading.withdraw()
        #expect(!system.isPublished)
        #expect(system.clocks.count == clocksBefore)
        #expect(system.fire(.play) == .noActionableNowPlayingItem)

        transcript.publish(title: "Weekly", clock: clock, isPlaying: false)
        #expect(system.isPublished)
    }

    @Test("a transcript only loaded never takes the keys, and the main window's and an entry window's hand over when one closes")
    func twoTranscripts() {
        let system = RecordingNowPlaying()
        let owner = NowPlayingOwner(system: system)
        let main = TranscriptPlayback()
        let entry = TranscriptPlayback()
        main.publishNowPlaying(to: owner.lane()) { "Main" }
        entry.publishNowPlaying(to: owner.lane()) { "Entry" }
        main.isPlaying = true
        entry.seek(to: 4)
        #expect(system.clocks.last?.title == "Main")

        entry.isPlaying = true
        #expect(system.clocks.last?.title == "Entry")
        main.isPlaying = false
        #expect(system.clocks.last?.title == "Entry")

        entry.tearDown()
        #expect(!system.isPublished)
        main.isPlaying = true
        #expect(system.clocks.last?.title == "Main")
    }

    @Test("a transcript claims the keys once it plays, skips 5 s on next and previous, and lets go when its player goes")
    func transcriptPlayback() {
        let system = RecordingNowPlaying()
        let owner = NowPlayingOwner(system: system)
        let playback = TranscriptPlayback()
        playback.publishNowPlaying(to: owner.lane()) { "Weekly" }
        playback.durationSeconds = 120
        playback.seek(to: 30)
        #expect(!system.isPublished)

        playback.isPlaying = true
        let playing = system.clocks.last
        #expect(playing?.title == "Weekly")
        #expect(playing?.clock == NowPlayingClock(elapsed: 30, duration: 120, rate: 1))
        #expect(playing?.isPlaying == true)

        #expect(system.fire(.next) == .success)
        #expect(playback.currentTime == 35)
        #expect(system.clocks.last?.clock.elapsed == 35)
        system.fire(.previous)
        system.fire(.previous)
        #expect(playback.currentTime == 25)

        playback.isPlaying = false
        #expect(system.isPublished)
        #expect(system.clocks.last?.isPlaying == false)

        playback.tearDown()
        #expect(!system.isPublished)
        #expect(system.fire(.toggle) == .noActionableNowPlayingItem)
    }

    @Test("while a take, a dictation or live captions run, the keys can pause a transcript but not play or skip it")
    func refusedWhileBlocked() {
        let system = RecordingNowPlaying()
        let owner = NowPlayingOwner(system: system)
        let playback = TranscriptPlayback()
        let blocked = BlockedFlag()
        playback.publishNowPlaying(to: owner.lane()) { "Weekly" }
        playback.refusesRemoteCommands = { blocked.isOn }
        playback.durationSeconds = 60
        playback.seek(to: 20)
        playback.isPlaying = true
        playback.isPlaying = false

        blocked.isOn = true
        #expect(system.fire(.play) == .commandFailed)
        #expect(system.fire(.toggle) == .commandFailed)
        #expect(system.fire(.next) == .commandFailed)
        #expect(system.fire(.previous) == .commandFailed)
        #expect(playback.currentTime == 20)
        #expect(system.fire(.pause) == .success)
        playback.isPlaying = true
        #expect(system.fire(.toggle) == .success)
        playback.isPlaying = false

        blocked.isOn = false
        #expect(system.fire(.next) == .success)
        #expect(playback.currentTime == 25)
    }

    @Test("Now Playing's clock stands still while the transcript is paused")
    func pausedClockStandsStill() {
        let system = RecordingNowPlaying()
        let owner = NowPlayingOwner(system: system)
        let playback = TranscriptPlayback()
        playback.publishNowPlaying(to: owner.lane()) { "Weekly" }
        playback.setRate(1.5)
        playback.isPlaying = true
        #expect(system.clocks.last?.clock.rate == 1.5)
        playback.isPlaying = false
        #expect(system.clocks.last?.clock.rate == 0)
    }

    @Test("the reader and the transcripts share one owner over the system's Now Playing")
    func appSharesOneOwner() throws {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("nowplaying"))
        let system = try #require(model.nowPlayingOwner.system as? RecordingNowPlaying)
        model.playback.durationSeconds = 10
        model.playback.isPlaying = true
        #expect(system.isPublished)
        model.playback.tearDown()
        #expect(!system.isPublished)
    }

    @Test("in the app, a reading that yields to a take leaves the transcript paused before it out of Now Playing")
    func appReadingYieldsToTake() async throws {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("nowplaying-yield"))
        let system = try #require(model.nowPlayingOwner.system as? RecordingNowPlaying)
        model.transcript = Transcript(
            segments: (0..<4).map { TranscriptSegment(id: $0, start: Double($0), end: Double($0) + 1, text: "Segment number \($0) says something.") },
            language: "en",
            modelName: "stub"
        )
        model.phase = .ready
        model.playback.isPlaying = true
        model.playback.isPlaying = false
        await model.readAloud(ReadAloudRequest(kind: .transcript))
        await waitUntil { model.readAloud.state == .reading }
        #expect(system.publications.last?.isPlaying == true)

        model.installTestTake(source: .microphone, liveSource: StubSource())
        await waitUntil { model.readAloud.state == .paused(.take) }
        #expect(!system.isPublished)
        #expect(system.fire(.play) == .noActionableNowPlayingItem)
        #expect(!model.playback.isPlaying)

        model.endTestTake()
        await model.stopReading()
    }

    @Test("in the app, a take or a dictation keeps the keys from playing or skipping a paused transcript in either window")
    func appPlayersRefuseWhileBlocked() throws {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("nowplaying-refuse"))
        let system = try #require(model.nowPlayingOwner.system as? RecordingNowPlaying)
        model.playback.isPlaying = true
        model.playback.isPlaying = false
        model.installTestTake(source: .microphone, liveSource: StubSource())
        #expect(system.fire(.play) == .commandFailed)
        #expect(system.fire(.next) == .commandFailed)
        #expect(system.fire(.pause) == .success)
        model.endTestTake()

        let entry = model.entryWindows.session(for: "missing", model: model)
        entry.playback.isPlaying = true
        entry.playback.isPlaying = false
        model.dictationState = .listening
        #expect(system.clocks.last?.title == entry.title)
        #expect(system.fire(.toggle) == .commandFailed)
        #expect(system.fire(.previous) == .commandFailed)
        model.dictationState = .idle
        _ = model.entryWindows.release(entry)
    }

    private struct StubSource: AudioSource {
        func prepare() async throws -> URL { URL(fileURLWithPath: "/tmp/stub-\(UUID()).wav") }
        func cancel() async {}
        func estimatedDuration() async -> Double? { nil }
    }
}

@MainActor
private final class BlockedFlag {
    var isOn = false
}
