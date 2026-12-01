import AVFoundation
import Foundation
import Testing
@testable import ParolaCore

actor ListeningTranscriber: Transcriber {
    static let engineID = EngineID.whisperKit
    static let capabilities = EngineCapabilities.whisperKitDefaults

    private(set) var readURL: URL?
    private(set) var heard: MultiTrackFixtures.Heard?
    private(set) var onset: Double?
    private var loaded: String?

    func load(model: String) async throws { loaded = model }
    func unload() async { loaded = nil }
    func loadedModelName() async -> String? { loaded }

    func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
        readURL = url
        heard = try? MultiTrackFixtures.heard(in: url)
        onset = (try? MultiTrackFixtures.onset(in: url)) ?? nil
        return Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "ok")],
            language: "en", modelName: loaded ?? "?", sourceURL: url, durationSeconds: 1
        )
    }
}

/// A scratch folder, a session on a listening engine, and a folder for the copies it keeps to play.
struct TrackScene {
    let dir: URL
    let kept: URL
    let engine = ListeningTranscriber()
    let session: TranscriptionSession

    init(keeps: Bool = true) async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-tracks-test-\(UUID().uuidString)")
        kept = dir.appendingPathComponent("kept", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let registry = EngineRegistry()
        await registry.register(engineID: .whisperKit, capabilities: .whisperKitDefaults) { [engine] _ in engine }
        let store = ModelStore(modelsDirectory: dir)
        try store.seedInstalledModel("openai_whisper-tiny")
        session = TranscriptionSession(modelStore: store, registry: registry, fileReadClock: ContinuousClock(), ffmpegPath: { nil })
        if keeps { await session.useTrackProbes(keptCopiesIn: kept) }
    }

    func transcribe(_ file: URL) async throws -> Transcript {
        try await session.transcribe(source: FileAudioSource(url: file), options: TranscriptionOptions(model: "openai_whisper-tiny"))
    }

    func end() {
        try? FileManager.default.removeItem(at: dir)
    }
}

@Suite("Transcribing the audio track a player plays", .serialized)
struct TranscriptionSessionAudioTrackTests {
    private typealias Track = MultiTrackFixtures.Track
    private typealias Heard = MultiTrackFixtures.Heard
    private let high = MultiTrackFixtures.high
    private let low = MultiTrackFixtures.low

    @Test("a silent track a player would pick alone gives way to its alternate with sound, kept as the copy to play")
    func silentPickFallsBack() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "dubbed.mov", in: scene.dir, tracks: [Track(tone: nil), Track(tone: high, enabled: false)], alternates: true
        )

        let transcript = try await scene.transcribe(file)

        #expect(await scene.engine.heard == Heard(low: false, high: true))
        #expect(transcript.sourceURL == file)
        let read = try #require(await scene.engine.readURL)
        #expect(!FileManager.default.fileExists(atPath: read.path))
        #expect(!FileManager.default.fileExists(atPath: read.deletingLastPathComponent().path))
        let kept = try #require(PlaybackCopy.keptCopy(for: file, temporaryFolder: scene.kept))
        #expect(try MultiTrackFixtures.heard(in: kept) == Heard(low: false, high: true))
    }

    @Test("when every track is silent the default one is read, as before")
    func allSilent() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "quiet.mov", in: scene.dir, tracks: [Track(tone: nil), Track(tone: nil, enabled: false)], alternates: true
        )

        _ = try await scene.transcribe(file)

        #expect(await scene.engine.readURL == file)
        #expect(await scene.engine.heard == .silence)
    }

    @Test("a silence check that can't be read keeps the default track and the run goes on")
    func probeUnreadable() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        await scene.session.useTrackProbes(silence: { _, _, _ in nil }, keptCopiesIn: scene.kept)
        let file = try await MultiTrackFixtures.movie(
            "dubbed.mov", in: scene.dir, tracks: [Track(tone: nil), Track(tone: high, enabled: false)], alternates: true
        )

        _ = try await scene.transcribe(file)

        #expect(await scene.engine.readURL == file)
        #expect(PlaybackCopy.keptCopy(for: file, temporaryFolder: scene.kept) == nil)
    }

    @Test("a copy that fails leaves the file read as it is")
    func copyFails() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        struct Refused: Error {}
        await scene.session.useTrackProbes(copier: { _, _, _, _ in throw Refused() }, keptCopiesIn: scene.kept)
        let file = try await MultiTrackFixtures.movie(
            "commentary.mov", in: scene.dir, tracks: [Track(tone: low, enabled: false), Track(tone: high)]
        )

        _ = try await scene.transcribe(file)

        #expect(await scene.engine.readURL == file)
        #expect(await scene.engine.heard == Heard(low: true, high: false))
    }

    @Test("a disabled first track is left out and the enabled one is read")
    func disabledFirstTrack() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "commentary.mov", in: scene.dir, tracks: [Track(tone: low, enabled: false), Track(tone: high)]
        )

        _ = try await scene.transcribe(file)

        #expect(await scene.engine.heard == Heard(low: false, high: true))
        #expect(PlaybackCopy.keptCopy(for: file, temporaryFolder: scene.kept) == nil)
    }

    @Test("one AAC track is copied as it is, not encoded again")
    func singleTrackPassesThrough() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-tracks-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try await MultiTrackFixtures.movie(
            "commentary.mov", in: dir, tracks: [Track(tone: low, enabled: false), Track(tone: high)], aac: true
        )
        let made = try await AudioTrackCopy.make(of: file, tracks: [2], to: dir.appendingPathComponent("copy"))

        #expect(made.mode == .passthrough)
        #expect(try MultiTrackFixtures.heard(in: made.url) == Heard(low: false, high: true))
    }

    @Test("a track that starts late keeps its place on the file's clock")
    func lateTrackKeepsItsTime() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "late.mov", in: scene.dir,
            tracks: [Track(tone: nil), Track(tone: high, enabled: false, start: 2)], alternates: true, aac: true
        )

        _ = try await scene.transcribe(file)

        let onset = try #require(await scene.engine.onset)
        #expect(abs(onset - 2) < 0.1)
    }

    @Test("the stored length is the transcribed track's, not the first track's")
    func durationOfTheReadTrack() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "long.mov", in: scene.dir,
            tracks: [Track(tone: nil, enabled: false), Track(tone: high, start: 2)], aac: true
        )

        let transcript = try await scene.transcribe(file)

        let seconds = try #require(transcript.durationSeconds)
        #expect(abs(seconds - 5) < 0.1)
    }

    @Test("two enabled tracks are read mixed, as a player plays them")
    func enabledTracksMix() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie("both.mov", in: scene.dir, tracks: [Track(tone: low), Track(tone: high)])

        _ = try await scene.transcribe(file)

        #expect(await scene.engine.heard == Heard(low: true, high: true))
    }

    @Test("of two alternates the default one is read, as it is today")
    func alternateDefault() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "languages.mov", in: scene.dir, tracks: [Track(tone: low), Track(tone: high, enabled: false)], alternates: true
        )

        _ = try await scene.transcribe(file)

        #expect(await scene.engine.heard == Heard(low: true, high: false))
        #expect(await scene.engine.readURL == file)
    }

    @Test("a disabled track outside any group is never taken, even when the enabled one is silent")
    func disabledTrackStaysOut() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "quiet.mov", in: scene.dir, tracks: [Track(tone: nil), Track(tone: high, enabled: false)]
        )

        _ = try await scene.transcribe(file)

        #expect(await scene.engine.heard == .silence)
        #expect(await scene.engine.readURL == file)
    }

    @Test("a file with one ordinary track is handed to the engine as it is")
    func ordinaryFileAsItIs() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try MultiTrackFixtures.ordinary("memo.m4a", in: scene.dir, tone: low)

        _ = try await scene.transcribe(file)

        #expect(await scene.engine.readURL == file)
        #expect(await scene.engine.heard == Heard(low: true, high: false))
    }

    @Test("a video with no audio track fails with its own message and the engine never runs")
    func videoWithoutSound() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.videoWithoutSound("silent-film.mov", in: scene.dir)

        let error = await #expect(throws: ParolaError.self) { try await scene.transcribe(file) }
        guard case .unreadableFile(let name, let reason)? = error else {
            Issue.record("expected unreadableFile, got \(String(describing: error))")
            return
        }
        #expect(name == "silent-film.mov")
        #expect(reason == FixedFailureText.fileHasNoAudioTrack)
        #expect(error?.errorDescription == "silent-film.mov has no audio track.")
        #expect(await scene.engine.readURL == nil)
    }

    @Test("a video whose one audio track is silent runs as before, not as a file with no audio track")
    func silentAudioTrack() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "blank.mov", in: scene.dir, tracks: [Track(tone: nil)], video: true
        )
        let audio = try await AVURLAsset(url: file).loadTracks(withMediaType: .audio)
        try #require(audio.count == 1)

        _ = try await scene.transcribe(file)

        #expect(await scene.engine.readURL == file)
    }

    @Test(
        "Detect Speakers Again hears what the run heard",
        arguments: [(true, "dubbed.mov"), (false, "commentary.mov")]
    )
    func relabelHearsTheRunsTrack(fallsBack: Bool, name: String) async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let tracks = fallsBack
            ? [Track(tone: nil), Track(tone: high, enabled: false)]
            : [Track(tone: low, enabled: false), Track(tone: high)]
        let file = try await MultiTrackFixtures.movie(name, in: scene.dir, tracks: tracks, alternates: fallsBack)
        let diarized = DiarizedHearing()
        await scene.session.useDiarization { transcript, url, _ in
            await diarized.note(try MultiTrackFixtures.heard(in: url))
            return transcript
        }

        let transcript = try await scene.transcribe(file)
        _ = try await scene.session.relabelSpeakers(transcript: transcript, audioURL: file, numberOfSpeakers: nil)

        let engineHeard = await scene.engine.heard
        #expect(engineHeard == Heard(low: false, high: true))
        #expect(await diarized.heard == engineHeard)
    }

    @Test("a copy that won't open is made again encoded, and when that won't open either the file is read as it is")
    func unreadableCopy() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "commentary.mov", in: scene.dir, tracks: [Track(tone: low, enabled: false), Track(tone: high)]
        )
        let junk: AudioTrackCopy.Maker = { _, _, base, passthrough in
            let url = base.appendingPathExtension("m4a")
            try Data("not audio".utf8).write(to: url)
            return AudioTrackCopy.Made(url: url, mode: passthrough ? .passthrough : .encoded)
        }
        await scene.session.useTrackProbes(copier: { url, tracks, base, passthrough in
            passthrough
                ? try await junk(url, tracks, base, passthrough)
                : try await AudioTrackCopy.make(of: url, tracks: tracks, to: base, passthrough: false)
        }, keptCopiesIn: scene.kept)

        _ = try await scene.transcribe(file)
        #expect(await scene.engine.heard == Heard(low: false, high: true))

        await scene.session.useTrackProbes(copier: junk, keptCopiesIn: scene.kept)
        _ = try await scene.transcribe(file)
        #expect(await scene.engine.readURL == file)
    }

    @Test("a later run of the same file that reads the player's pick drops the copy an earlier fallback kept")
    func staleKeptCopyDropped() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "dubbed.mov", in: scene.dir, tracks: [Track(tone: nil), Track(tone: high, enabled: false)], alternates: true
        )
        _ = try await scene.transcribe(file)
        try #require(PlaybackCopy.keptCopy(for: file, temporaryFolder: scene.kept) != nil)
        await scene.session.useTrackProbes(silence: { _, _, _ in nil }, keptCopiesIn: scene.kept)

        _ = try await scene.transcribe(file)

        #expect(PlaybackCopy.keptCopy(for: file, temporaryFolder: scene.kept) == nil)
    }

    @Test("copies no entry took within a day are swept at the first run; newer ones and other files stay")
    func oldKeptCopiesSwept() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        try FileManager.default.createDirectory(at: scene.kept, withIntermediateDirectories: true)
        let old = scene.kept.appendingPathComponent("0123456789abcdef-100-200.m4a")
        let fresh = scene.kept.appendingPathComponent("fedcba9876543210-100-200.m4a")
        let other = scene.kept.appendingPathComponent("notes.m4a")
        for file in [old, fresh, other] { try Data("x".utf8).write(to: file) }
        let twoDaysAgo = Date().addingTimeInterval(-2 * 24 * 3600)
        for file in [old, other] { try FileManager.default.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: file.path) }
        let file = try MultiTrackFixtures.ordinary("memo.m4a", in: scene.dir, tone: low)

        _ = try await scene.transcribe(file)

        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test("a session that isn't asked to keep copies, as the CLI's, keeps none")
    func keepsNothingUnasked() async throws {
        let scene = try await TrackScene(keeps: false)
        defer { scene.end() }
        let file = try await MultiTrackFixtures.movie(
            "dubbed.mov", in: scene.dir, tracks: [Track(tone: nil), Track(tone: high, enabled: false)], alternates: true
        )

        _ = try await scene.transcribe(file)

        #expect(await scene.engine.heard == Heard(low: false, high: true))
        #expect(PlaybackCopy.keptCopy(for: file) == nil)
        let read = try #require(await scene.engine.readURL)
        #expect(!FileManager.default.fileExists(atPath: read.deletingLastPathComponent().path))
    }

    actor DiarizedHearing {
        private(set) var heard: MultiTrackFixtures.Heard?
        func note(_ heard: MultiTrackFixtures.Heard) { self.heard = heard }
    }
}

@Suite("Which audio tracks the track list alone settles")
struct AudioTrackPlanTests {
    private typealias Track = AudioTrackChoice.Track

    @Test("a muxed stream is read as it is, never as a file with no audio")
    func muxedReadsAsItIs() {
        #expect(AudioTrackChoice.plan([Track(id: 1, mediaType: .muxed)]) == .settled(.asIs))
        #expect(AudioTrackChoice.plan([Track(id: 1, mediaType: .video), Track(id: 2, mediaType: .muxed)]) == .settled(.asIs))
    }

    @Test("video alone has no audio track")
    func videoAlone() {
        #expect(AudioTrackChoice.plan([Track(id: 1, mediaType: .video)]) == .settled(.noAudioTrack))
    }

    @Test("a video whose one audio track holds nothing is read as it is, not as a file with no audio")
    func emptyAudioTrackWithVideo() {
        #expect(AudioTrackChoice.plan([Track(id: 1, mediaType: .video), Track(id: 2, mediaType: .audio, isEmpty: true)]) == .settled(.asIs))
    }

    @Test("an empty track among tracks that play together is skipped")
    func emptyTrackSkipped() {
        let tracks = [Track(id: 1, mediaType: .audio, isEmpty: true), Track(id: 2, mediaType: .audio), Track(id: 3, mediaType: .audio)]
        #expect(AudioTrackChoice.plan(tracks) == .pick([2, 3], fallbacks: [], first: 1))
    }
}

@Suite("Playing the audio track that was transcribed", .serialized)
struct PlayedTrackCopyTests {
    private typealias Track = MultiTrackFixtures.Track

    @Test("an entry plays the track its run fell back to, from the copy the run kept, without probing again")
    func entryPlaysTheKeptCopy() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let bundle = scene.dir.appendingPathComponent("entry.parola", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let media = try await MultiTrackFixtures.movie(
            "audio.mov", in: bundle, tracks: [Track(tone: nil), Track(tone: MultiTrackFixtures.high, enabled: false)], alternates: true
        )
        _ = try await scene.transcribe(media)
        let calls = Calls()
        let copies = PlaybackCopies(ffmpegPath: { calls.note(); return nil }, temporaryFolder: scene.kept)

        let copy = try #require(await copies.audio(for: media))

        #expect(copy.deletingLastPathComponent() == bundle)
        #expect(try MultiTrackFixtures.heard(in: copy) == MultiTrackFixtures.Heard(low: false, high: true))
        #expect(calls.value == 0)
    }

    @Test("playing a late track's copy under the video starts it once, at its own time")
    func lateTrackPlaysOnTime() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let media = try await MultiTrackFixtures.movie(
            "late.mov", in: scene.dir,
            tracks: [Track(tone: nil), Track(tone: MultiTrackFixtures.high, enabled: false, start: 2)],
            alternates: true, aac: true, video: true
        )
        _ = try await scene.transcribe(media)
        let copy = try #require(PlaybackCopy.keptCopy(for: media, temporaryFolder: scene.kept))

        let asset = await PlaybackCopy.playerAsset(media: media, audio: copy)

        #expect(asset is AVComposition)
        let onset = try #require(try await Self.onset(of: asset))
        #expect(abs(onset - 2) < 0.1)
    }

    @Test("enabled tracks a player already mixes need no copy")
    func mixedTracksPlayAsTheyAre() async throws {
        let scene = try await TrackScene()
        defer { scene.end() }
        let bundle = scene.dir.appendingPathComponent("entry.parola", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let media = try await MultiTrackFixtures.movie(
            "audio.mov", in: bundle, tracks: [Track(tone: nil), Track(tone: MultiTrackFixtures.high)]
        )
        _ = try await scene.transcribe(media)

        #expect(await PlaybackCopies(ffmpegPath: { nil }, temporaryFolder: scene.kept).audio(for: media) == nil)
    }

    @Test("a copy kept for a file outside the library moves into the entry made from it")
    func entryAdoptsTheKeptCopy() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-adopt-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = try MultiTrackFixtures.ordinary("talk.m4a", in: dir, tone: MultiTrackFixtures.high)
        let kept = try #require(PlaybackCopy.destination(for: source, temporaryFolder: PlaybackCopies.defaultTemporaryFolder))
        defer { try? FileManager.default.removeItem(at: kept) }
        try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: kept)
        let library = dir.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let store = LibraryStore(libraryURL: library, extraIndexer: nil)

        let entry = try await store.add(
            transcript: Transcript(segments: [], language: "en", modelName: "m", sourceURL: source, durationSeconds: 3),
            audioSource: source
        )

        #expect(!FileManager.default.fileExists(atPath: kept.path))
        let media = try #require(ParolaDocument.audioURL(in: entry.bundleURL, manifest: entry.manifest))
        #expect(PlaybackCopy.keptCopy(for: media) != nil)
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func note() { lock.withLock { count += 1 } }
    }

    private static func onset(of asset: AVAsset) async throws -> Double? {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: 16_000,
        ])
        reader.add(output)
        reader.startReading()
        var position = 0
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            var samples = [Float](repeating: 0, count: count)
            _ = samples.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 4, destination: $0.baseAddress!) }
            if let index = samples.firstIndex(where: { abs($0) > 0.05 }) { return Double(position + index) / 16_000 }
            position += count
        }
        return nil
    }
}

@Suite("Clean-up touches only what it made", .serialized)
struct CopyCleanUpTests {
    private func folder(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("a copy's folder is deleted only when it is a scratch folder")
    func scratchOnly() throws {
        let scratch = try ConvertScratch.make()
        let user = try folder("parola-user-")
        defer { try? FileManager.default.removeItem(at: user) }
        let mine = scratch.appendingPathComponent("copy.m4a")
        let theirs = user.appendingPathComponent("talk.m4a")
        try Data("a".utf8).write(to: mine)
        try Data("b".utf8).write(to: theirs)

        ConvertScratch.discard(holding: mine)
        ConvertScratch.discard(holding: theirs)

        #expect(!FileManager.default.fileExists(atPath: scratch.path))
        #expect(FileManager.default.fileExists(atPath: theirs.path))
    }

    @Test("keeping a copy in a bundle replaces only the names copies are given; a look-alike stays")
    func lookAlikeSurvives() throws {
        let dir = try folder("parola-keep-test-")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = dir.appendingPathComponent("Interview.parola", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let media = bundle.appendingPathComponent("audio.mov")
        try Data("media".utf8).write(to: media)
        let lookAlike = bundle.appendingPathComponent("playback-final.m4a")
        let older = bundle.appendingPathComponent("playback-1-2.m4a")
        try Data("mine".utf8).write(to: lookAlike)
        try Data("old".utf8).write(to: older)
        let copy = try ConvertScratch.make().appendingPathComponent("copy.m4a")
        try Data("copy".utf8).write(to: copy)

        #expect(PlaybackCopy.keep(copy, for: media, temporaryFolder: dir))

        #expect(FileManager.default.fileExists(atPath: lookAlike.path))
        #expect(!FileManager.default.fileExists(atPath: older.path))
        #expect(try Data(contentsOf: media) == Data("media".utf8))
        #expect(PlaybackCopy.keptCopy(for: media, temporaryFolder: dir) != nil)
    }

    @Test("a bundle deleted during the run is not made again to hold its copy")
    func goneBundleStaysGone() throws {
        let dir = try folder("parola-keep-test-")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = dir.appendingPathComponent("entry.parola", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let media = bundle.appendingPathComponent("audio.mov")
        try Data("media".utf8).write(to: media)
        let copy = try ConvertScratch.make().appendingPathComponent("copy.m4a")
        try Data("copy".utf8).write(to: copy)
        let destination = try #require(PlaybackCopy.destination(for: media, temporaryFolder: dir))
        try FileManager.default.removeItem(at: bundle)

        #expect(!PlaybackCopy.keep(copy, for: media, temporaryFolder: dir))
        #expect(!FileManager.default.fileExists(atPath: destination.deletingLastPathComponent().path))
    }
}

@Suite("Loudness of what is heard", .serialized)
struct HeardLoudnessTests {
    private typealias Track = MultiTrackFixtures.Track

    @Test("the bars measure the tracks a player plays, not a disabled one")
    func disabledTrackLeftOut() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-heard-loudness-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try await MultiTrackFixtures.movie(
            "commentary.mov", in: dir, tracks: [Track(tone: MultiTrackFixtures.low, enabled: false), Track(tone: nil)]
        )

        let peaks = try await LoudnessPeaks.measure(file)

        let loudest = try #require(peaks.levels.max())
        #expect(LoudnessPeaks.decibels(level: loudest) < -90)
    }

    @Test("after a fallback the bars measure the kept copy that plays")
    func keptCopyMeasuredFirst() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-heard-loudness-\(UUID().uuidString)")
        let bundle = dir.appendingPathComponent("entry.parola", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let media = try await MultiTrackFixtures.movie(
            "audio.mov", in: bundle, tracks: [Track(tone: nil), Track(tone: MultiTrackFixtures.high, enabled: false)], alternates: true
        )
        let copy = try #require(PlaybackCopy.destination(for: media, temporaryFolder: dir))
        _ = try MultiTrackFixtures.ordinary(copy.lastPathComponent, in: bundle, tone: MultiTrackFixtures.high)
        let measured = MeasuredFiles()

        let result = await LoudnessSidecar.loadOrMeasure(bundle: bundle, media: media) { url in
            await measured.note(url)
            return try await LoudnessPeaks.measure(url)
        }

        #expect(result != nil)
        #expect(await measured.files == [copy])
    }

    actor MeasuredFiles {
        private(set) var files: [URL] = []
        func note(_ url: URL) { files.append(url) }
    }
}
