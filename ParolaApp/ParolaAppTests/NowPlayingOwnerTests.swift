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
    @Test("the one that plays holds the keys, the other gets them back when it lets go, and nothing is published with nothing loaded")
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
        reading.publish(title: "Reading", unitIndex: 1, unitCount: 2, isPlaying: false)
        system.fire(.next)
        #expect(heard == ["reading", "transcript"])
        #expect(system.clocks.last?.title == "Weekly")
        #expect(system.publications.count == 1)

        transcript.withdraw()
        #expect(system.isPublished)
        #expect(system.publications.last?.unitIndex == 1)
        system.fire(.toggle)
        #expect(heard == ["reading", "transcript", "reading"])

        reading.withdraw()
        #expect(!system.isPublished)
        #expect(system.fire(.toggle) == .noActionableNowPlayingItem)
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
}
