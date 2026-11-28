import Foundation
import Testing
import ParolaTestSupport
@testable import ParolaCore

private func line(_ id: Int, _ start: Double, _ end: Double, _ text: String, words: [(String, Double, Double)]? = nil) -> TranscriptSegment {
    TranscriptSegment(
        id: id, start: start, end: end, text: text,
        words: words?.enumerated().map { index, word in
            WordTiming(id: "\(id)-\(index)", word: word.0, start: word.1, end: word.2, probability: 0.9)
        }
    )
}

private func part(_ speaker: String, _ segments: [TranscriptSegment]) -> ConversationMerge.Part {
    ConversationMerge.Part(speaker: speaker, transcript: Transcript(segments: segments, language: "en", modelName: "stub"))
}

/// One level per 50 ms window, in dBFS, for each stretch of seconds.
private func levels(_ stretches: [(seconds: Double, decibels: Double)]) -> [Double] {
    stretches.flatMap { stretch in
        Array(repeating: pow(10, stretch.decibels / 10), count: Int((stretch.seconds / TrackLevels.window).rounded()))
    }
}

/// Per file name, what the engine hears in it; a name in `failing` fails, one in `holding` waits until it is cancelled.
private actor TrackStub: Transcriber {
    static let engineID = EngineID.whisperKit
    static let capabilities = EngineCapabilities.whisperKitDefaults

    let lines: [String: [TranscriptSegment]]
    let failing: Set<String>
    let holding: Set<String>
    let held = Awaitable(0)
    private var loaded: String?

    init(lines: [String: [TranscriptSegment]], failing: Set<String> = [], holding: Set<String> = []) {
        self.lines = lines
        self.failing = failing
        self.holding = holding
    }

    func load(model: String) async throws { loaded = model }
    func unload() async { loaded = nil }
    func loadedModelName() async -> String? { loaded }

    func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
        let name = url.lastPathComponent
        if failing.contains(name) { throw ParolaError.transcriptionFailed("the engine gave up on \(name)") }
        if holding.contains(name) {
            held.increment()
            try await MockTranscriberGate().wait()
        }
        handlers.onProgress?(1)
        return Transcript(segments: lines[name] ?? [], language: "en", modelName: loaded ?? "?", sourceURL: url, durationSeconds: 2)
    }
}

private struct Scratch {
    let folder: URL
    let alice: URL
    let bob: URL

    var tracks: [ConversationTrack] { [ConversationTrack(url: alice, speaker: "Alice"), ConversationTrack(url: bob, speaker: "Bob")] }

    /// Alice speaks for the first two seconds and Bob for the next two, each on a microphone of their own.
    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-conversation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let voice = TestAudio.sine(seconds: 2, hz: 220, amplitude: 0.3)
        let quiet = [Float](repeating: 0, count: voice.count)
        alice = try TestAudio.write(channels: [voice + quiet], to: folder.appendingPathComponent("alice.wav"))
        bob = try TestAudio.write(channels: [quiet + voice], to: folder.appendingPathComponent("bob.wav"))
    }

    var leftovers: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0 != "alice.wav" && $0 != "bob.wav" }.sorted()
    }

    func session(_ stub: TrackStub) async throws -> TranscriptionSession {
        let registry = EngineRegistry()
        await registry.register(engineID: .whisperKit, capabilities: .whisperKitDefaults) { _ in stub }
        let models = folder.appendingPathComponent("models")
        let store = ModelStore(modelsDirectory: models)
        try store.seedInstalledModel("openai_whisper-tiny")
        return TranscriptionSession(modelStore: store, registry: registry, idleTimeout: 5)
    }

    static let lines = [
        "alice.wav": [line(0, 0.2, 1.8, "Hi Bob, welcome to the show.")],
        "bob.wav": [line(0, 2.2, 3.8, "Thanks for having me.")],
    ]
}

@Suite("Conversation from one file per speaker")
struct ConversationTests {
    @Test("segments from every track come out in time order, under their track's speaker, with their word timings")
    func mergeOrdersByStart() {
        let merged = ConversationMerge.merge([
            part("Alice", [
                line(0, 0, 2, "Hi Bob.", words: [("Hi", 0, 0.8), ("Bob.", 0.9, 2)]),
                line(1, 5, 6, "Bye."),
            ]),
            part("Bob", [line(0, 2.5, 4, "Hi Alice.", words: [("Hi", 2.5, 3), ("Alice.", 3.1, 4)])]),
            part("Carol", [line(0, 1, 3, "Hello both.")]),
        ], levels: nil)

        #expect(merged.segments.map(\.text) == ["Hi Bob.", "Hello both.", "Hi Alice.", "Bye."])
        #expect(merged.segments.map(\.speaker) == ["Alice", "Carol", "Bob", "Alice"])
        #expect(merged.segments.map(\.id) == [0, 1, 2, 3])
        let first = merged.segments.first?.words
        let third = merged.segments.dropFirst(2).first?.words
        #expect(first?.map(\.start) == [0, 0.9])
        #expect(first?.map(\.end) == [0.8, 2])
        #expect(third?.map(\.word) == ["Hi", "Alice."])
        #expect(third?.map(\.id) == ["2-0", "2-1"])
        #expect(third?.map(\.start) == [2.5, 3.1])
    }

    @Test("a voice leaking into the other microphone is dropped, two people talking at once are both kept, and a louder track with no words of its own drops nothing")
    func leaksAreDroppedCrosstalkIsKept() {
        let alice = levels([(2, -20), (2, -20), (2, -38), (1, -40)])
        let bob = levels([(2, -40), (2, -21), (2, -20), (1, -20)])
        let merged = ConversationMerge.merge([
            part("Alice", [
                line(0, 0, 2, "Alice talks."),
                line(1, 2, 4, "Alice over Bob."),
                line(2, 4, 6, "Bob, heard by Alice."),
                line(3, 6, 7, "Alice aside."),
            ]),
            part("Bob", [
                line(0, 0, 2, "Alice, heard by Bob."),
                line(1, 2, 4, "Bob over Alice."),
                line(2, 4, 6, "Bob talks."),
            ]),
        ], levels: TrackLevels(tracks: [alice, bob]))

        #expect(merged.segments.map(\.text) == ["Alice talks.", "Alice over Bob.", "Bob over Alice.", "Bob talks.", "Alice aside."])
        #expect(merged.segments.map(\.speaker) == ["Alice", "Alice", "Bob", "Bob", "Alice"])
    }

    @Test("the mixdown runs as long as the longest track, whatever each track's rate, and holds every track")
    func mixdownLastsAsLongAsTheLongestTrack() throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let long = try TestAudio.write(
            channels: [TestAudio.sine(seconds: 5.5, hz: 330, amplitude: 0.3, sampleRate: 44_100)], sampleRate: 44_100,
            to: scratch.folder.appendingPathComponent("carol.wav")
        )
        let tracks = scratch.tracks + [ConversationTrack(url: long, speaker: "Carol")]
        let target = scratch.folder.appendingPathComponent("mix.m4a")

        let levels = try ConversationMixdown.mix(tracks, into: target, isCancelled: { false })

        let mixed = try TestAudio.read(target)
        #expect(abs(mixed.seconds - 5.5) < 0.01)
        #expect(mixed.channels.count == 1)
        #expect(mixed.rms(channel: 0, from: 0.5, to: 1.5) > 0.2)
        #expect(mixed.rms(channel: 0, from: 4.5, to: 5.2) > 0.2)
        #expect(levels.tracks.count == 3)
        #expect(levels.tracks.allSatisfy { abs(Double($0.count) * TrackLevels.window - 5.5) < 0.06 })
    }

    @Test("a mixdown cancelled partway leaves no file behind")
    func cancelledMixdownLeavesNothing() throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let target = scratch.folder.appendingPathComponent("mix.m4a")

        #expect(throws: CancellationError.self) {
            try ConversationMixdown.mix(scratch.tracks, into: target, isCancelled: { true })
        }
        #expect(scratch.leftovers.isEmpty)
    }

    @Test("a track the engine fails on fails the whole run, names that track, and leaves no mixdown")
    func failingTrackFailsTheRun() async throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let session = try await scratch.session(TrackStub(lines: Scratch.lines, failing: ["bob.wav"]))
        let target = scratch.folder.appendingPathComponent("mix.m4a")

        let failure = await #expect(throws: ConversationTrackFailure.self) {
            try await ConversationTranscription.run(
                tracks: scratch.tracks, options: TranscriptionOptions(model: "openai_whisper-tiny"), session: session, mixdown: target
            )
        }
        #expect(failure?.track.speaker == "Bob")
        #expect(failure?.description.contains("bob.wav") == true)
        #expect(scratch.leftovers == ["models"])
    }

    @Test("a run cancelled on its second track stops there and leaves no mixdown")
    func cancelledRunLeavesNothing() async throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let stub = TrackStub(lines: Scratch.lines, holding: ["bob.wav"])
        let session = try await scratch.session(stub)
        let target = scratch.folder.appendingPathComponent("mix.m4a")

        let run = Task {
            try await ConversationTranscription.run(
                tracks: scratch.tracks, options: TranscriptionOptions(model: "openai_whisper-tiny"), session: session, mixdown: target
            )
        }
        await stub.held.wait(atLeast: 1, "the second track to start")
        run.cancel()

        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(scratch.leftovers == ["models"])
    }

    @Test("a queued conversation is one job: one transcript under both speakers, its mixdown where the job says, progress across the tracks")
    func queueRunsAConversationAsOneJob() async throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let session = try await scratch.session(TrackStub(lines: Scratch.lines))
        let job = BatchJob(url: scratch.folder.appendingPathComponent("Chat.m4a"), tracks: scratch.tracks)

        let events = await BatchQueue(session: session).process(jobs: [job], options: TranscriptionOptions(model: "openai_whisper-tiny"))
        var transcript: Transcript?
        var fractions: [Double] = []
        var failure: String?
        for await event in events {
            switch event {
            case .completed(_, let finished): transcript = finished
            case .progress(_, let fraction): fractions.append(fraction)
            case .failed(_, let reason, _): failure = reason
            default: break
            }
        }

        #expect(failure == nil)
        #expect(transcript?.segments.map(\.speaker) == ["Alice", "Bob"])
        #expect(transcript?.segments.map(\.text) == ["Hi Bob, welcome to the show.", "Thanks for having me."])
        #expect(FileManager.default.fileExists(atPath: job.url.path))
        #expect(fractions.contains { $0 > 0.3 && $0 < 0.7 })
        #expect(fractions == fractions.sorted())
    }
}
