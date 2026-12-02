import AVFoundation
import Foundation
import Testing
@testable import ParolaCore

@Suite("Transcribing an audio track picked by hand", .serialized)
struct AudioTrackPickTests {
    private typealias Track = MultiTrackFixtures.Track
    private typealias Heard = MultiTrackFixtures.Heard
    private typealias Described = AudioTrackChoice.Track

    @Test("a pick is read alone; it plays as it is only when it is the first track and the one a player plays")
    func plans() {
        let first = Described(id: 1, mediaType: .audio)
        let second = Described(id: 2, mediaType: .audio, isEnabled: false)
        let video = Described(id: 3, mediaType: .video)

        #expect(AudioTrackChoice.plan(chosen: 2, among: [first, second, video]) == .tracks([2], heardByPlayer: false))
        #expect(AudioTrackChoice.plan(chosen: 1, among: [first, second, video]) == .asIs)
        #expect(AudioTrackChoice.plan(chosen: 9, among: [first, second]) == nil)
        #expect(AudioTrackChoice.plan(chosen: 3, among: [first, second, video]) == nil)
        #expect(AudioTrackChoice.plan(chosen: 2, among: [first, Described(id: 2, mediaType: .audio, isEmpty: true)]) == nil)
        let played = Described(id: 2, mediaType: .audio)
        let off = Described(id: 1, mediaType: .audio, isEnabled: false)
        #expect(AudioTrackChoice.plan(chosen: 2, among: [off, played]) == .tracks([2], heardByPlayer: true))
        #expect(AudioTrackChoice.plan(chosen: 1, among: [Described(id: 1, mediaType: .muxed)]) == nil)
    }

    @Test("the list numbers a file's audio tracks and names the language each one is in")
    func listsTracks() async throws {
        let scene = try await TrackScene(keeps: false)
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "dubbed.mov", in: scene.dir,
            tracks: [Track(tone: MultiTrackFixtures.low, language: "ita"), Track(tone: MultiTrackFixtures.high, enabled: false, language: "eng")]
        )

        let tracks = await AudioTrackList.load(from: file)

        #expect(tracks.map(\.number) == [1, 2])
        #expect(tracks.map(\.languageCode) == ["it", "en"])
        #expect(Set(tracks.map(\.id)).count == 2)
    }

    @Test("a track the player leaves off is read when picked, recorded on the transcript, and kept as the copy to play")
    func picksAnotherTrack() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "dubbed.mov", in: scene.dir, tracks: [Track(tone: MultiTrackFixtures.low), Track(tone: MultiTrackFixtures.high, enabled: false)]
        )
        let second = try #require(await AudioTrackList.load(from: file).last)

        let transcript = try await scene.session.transcribe(
            source: FileAudioSource(url: file), options: TranscriptionOptions(model: "openai_whisper-tiny", audioTrack: second.id)
        )

        #expect(await scene.engine.heard == Heard(low: false, high: true))
        #expect(transcript.audioTrack == second.id)
        #expect(transcript.sourceURL == file)
        let kept = try #require(PlaybackCopy.keptCopy(for: file, temporaryFolder: scene.kept))
        #expect(try MultiTrackFixtures.heard(in: kept) == Heard(low: false, high: true))
    }

    @Test("picking the track a player plays reads the file as it is and keeps no copy")
    func picksThePlayersTrack() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "dubbed.mov", in: scene.dir, tracks: [Track(tone: MultiTrackFixtures.low), Track(tone: MultiTrackFixtures.high, enabled: false)]
        )
        let first = try #require(await AudioTrackList.load(from: file).first)

        let transcript = try await scene.session.transcribe(
            source: FileAudioSource(url: file), options: TranscriptionOptions(model: "openai_whisper-tiny", audioTrack: first.id)
        )

        #expect(await scene.engine.readURL == file)
        #expect(transcript.audioTrack == first.id)
        #expect(PlaybackCopy.keptCopy(for: file, temporaryFolder: scene.kept) == nil)
    }

    @Test("a pick the file has no track for reads what a player plays and records no pick")
    func unknownPick() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "dubbed.mov", in: scene.dir, tracks: [Track(tone: MultiTrackFixtures.low), Track(tone: MultiTrackFixtures.high, enabled: false)]
        )

        let transcript = try await scene.session.transcribe(
            source: FileAudioSource(url: file), options: TranscriptionOptions(model: "openai_whisper-tiny", audioTrack: 77)
        )

        #expect(await scene.engine.heard == Heard(low: true, high: false))
        #expect(transcript.audioTrack == nil)
    }
}
