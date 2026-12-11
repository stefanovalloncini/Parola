import AVFoundation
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

private func part(
    _ speaker: String, _ segments: [TranscriptSegment], language: String = "en", detection: LanguageDetection? = nil,
    skipped: SkippedAudio? = nil
) -> ConversationMerge.Part {
    ConversationMerge.Part(
        speaker: speaker,
        transcript: Transcript(segments: segments, language: language, modelName: "stub", languageDetection: detection, skippedAudio: skipped)
    )
}

/// One level per 50 ms window, in dBFS, for each stretch of seconds.
private func levels(_ stretches: [(seconds: Double, decibels: Double)]) -> [Double] {
    stretches.flatMap { stretch in
        Array(repeating: pow(10, stretch.decibels / 10), count: Int((stretch.seconds / TrackLevels.window).rounded()))
    }
}

/// Each line of the merged transcript as "Speaker: text".
private func said(_ transcript: Transcript) -> [String] {
    transcript.segments.map { "\($0.speaker ?? "?"): \($0.text)" }
}

/// Per file name, what the engine hears in it; a name in `failing` throws, in `holding` waits for a cancel, in `removing` takes a folder away.
private actor TrackStub: Transcriber {
    static let engineID = EngineID.whisperKit
    static let capabilities = EngineCapabilities.whisperKitDefaults

    let lines: [String: [TranscriptSegment]]
    let failing: [String: ParolaError]
    let holding: Set<String>
    let removing: [String: URL]
    /// Reads each file whole the way AVFoundation decodes it, so a file macOS stops decoding fails here as it does in an engine.
    let reads: Bool
    let held = Awaitable(0)
    private(set) var asked: [String] = []
    private var loaded: String?

    init(
        lines: [String: [TranscriptSegment]], failing: [String: ParolaError] = [:], holding: Set<String> = [],
        removing: [String: URL] = [:], reads: Bool = false
    ) {
        self.lines = lines
        self.failing = failing
        self.holding = holding
        self.removing = removing
        self.reads = reads
    }

    func load(model: String) async throws { loaded = model }
    func unload() async { loaded = nil }
    func loadedModelName() async -> String? { loaded }

    func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
        let name = url.lastPathComponent
        asked.append(name)
        if let failure = failing[name] { throw failure }
        if let folder = removing[name] { try FileManager.default.removeItem(at: folder) }
        if reads { _ = try TestAudio.read(url) }
        if holding.contains(name) {
            held.increment()
            try await MockTranscriberGate().wait()
        }
        handlers.onProgress?(1)
        let segments = lines[name] ?? lines[url.deletingPathExtension().lastPathComponent] ?? []
        return Transcript(segments: segments, language: "en", modelName: loaded ?? "?", sourceURL: url, durationSeconds: 2)
    }
}

private struct Scratch {
    let folder: URL
    let alice: URL
    let bob: URL

    var tracks: [ConversationTrack] { [ConversationTrack(url: alice, speaker: "Alice"), ConversationTrack(url: bob, speaker: "Bob")] }

    /// Alice speaks for the first two seconds and Bob for the next two, each on a microphone of their own.
    init(rate: Double = TestAudio.sampleRate) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-conversation-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let voice = TestAudio.sine(seconds: 2, hz: 220, amplitude: 0.3, sampleRate: rate)
        let quiet = [Float](repeating: 0, count: voice.count)
        alice = try TestAudio.write(channels: [voice + quiet], sampleRate: rate, to: folder.appendingPathComponent("alice.wav"))
        bob = try TestAudio.write(channels: [quiet + voice], sampleRate: rate, to: folder.appendingPathComponent("bob.wav"))
    }

    var leftovers: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0 != "alice.wav" && $0 != "bob.wav" && $0 != "models" }.sorted()
    }

    func session(
        _ stub: TrackStub, deadline: Duration = FileReadDeadline.header,
        ffmpeg: @escaping @Sendable () -> String? = TranscriptionSession.defaultFFmpegPath
    ) async throws -> TranscriptionSession {
        let registry = EngineRegistry()
        await registry.register(engineID: .whisperKit, capabilities: .whisperKitDefaults) { _ in stub }
        let models = folder.appendingPathComponent("models")
        let store = ModelStore(modelsDirectory: models)
        try store.seedInstalledModel("openai_whisper-tiny")
        return TranscriptionSession(
            modelStore: store, registry: registry, idleTimeout: 5, fileReadDeadline: deadline, fileReadClock: SuspendingClock(),
            ffmpegPath: ffmpeg
        )
    }

    /// A track whose file never opens, as one on a stalled share: a pipe nothing writes to.
    func stalledTrack(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        guard mkfifo(url.path, 0o644) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    static let lines = [
        "alice.wav": [line(0, 0.2, 1.8, "Hi Bob, welcome to the show.")],
        "bob.wav": [line(0, 2.2, 3.8, "Thanks for having me.")],
    ]

    static let options = TranscriptionOptions(model: "openai_whisper-tiny")
}

/// Opens the pipe's other end once a read waits on it, so that read moves from its open to a read that still waits; nil if none came.
private func writerOnceRead(_ pipe: URL) async -> Int32? {
    for _ in 0..<1_500 {
        let descriptor = open(pipe.path, O_WRONLY | O_NONBLOCK)
        if descriptor >= 0 { return descriptor }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return nil
}

/// Lets the read parked on the pipe go: a writer opened and closed again ends the file, and bytes that aren't audio end the read.
private func letGo(of pipe: URL) {
    let descriptor = open(pipe.path, O_WRONLY | O_NONBLOCK)
    guard descriptor >= 0 else { return }
    _ = Array(repeating: UInt8(0x2A), count: 4_096).withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    close(descriptor)
}

/// Lets the pipe go if the run under test never does, so a broken check fails the test instead of hanging the whole run.
private func backstop(_ pipe: URL) -> Task<Void, Never> {
    Task {
        guard (try? await Task.sleep(for: .seconds(20))) != nil else { return }
        letGo(of: pipe)
    }
}

/// A track's check that waits until the test lets it pass, one track at a time.
private final class SlowCheck: Sendable {
    let entered = Awaitable(0)
    private let release = DispatchSemaphore(value: 0)

    func pass() -> String? {
        entered.increment()
        release.wait()
        return "/usr/local/bin/ffmpeg"
    }

    func letGo() { release.signal() }
}

/// Lets a test hold the mix after its first chunk until it says so.
private final class MixHold: Sendable {
    let chunks = Awaitable(0)
    private let release = DispatchSemaphore(value: 0)

    func chunkWritten() {
        chunks.increment()
        release.wait()
    }

    func letGo() { release.signal() }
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

    @Test("the merged transcript says how its language was decided, from the track that speaks the most")
    func mergeKeepsTheLanguageDetection() {
        let merged = ConversationMerge.merge([
            part("Alice", [line(0, 0, 1, "Ciao.")], language: "it", detection: .detected("it")),
            part("Bob", [line(0, 1, 5, "Hello there, everyone.")], detection: .assumed("en")),
        ], levels: nil)

        #expect(merged.language == "en")
        #expect(merged.languageDetection == .assumed("en"))
    }

    @Test("a track read as silence marks the merged transcript, whichever track it is")
    func mergeCarriesASilencedTrack() {
        let silenced = SkippedAudio(seconds: 42, places: 1)
        for order in [[silenced, nil], [nil, silenced]] {
            let merged = ConversationMerge.merge([
                part("Alice", [line(0, 0, 5, "Alice talks at length here.")], skipped: order[0]),
                part("Bob", [line(0, 5, 6, "Hm.")], skipped: order[1]),
            ], levels: nil)
            #expect(merged.hasUnsureTrack == true)
        }
    }

    @Test("a track whose language was guessed marks the merged transcript, even when the track that speaks most was detected")
    func mergeCarriesAGuessedTrack() {
        let merged = ConversationMerge.merge([
            part("Alice", [line(0, 0, 5, "Alice talks at length here.")], detection: .detected("en")),
            part("Bob", [line(0, 5, 6, "Hm.")], detection: .assumed("en")),
        ], levels: nil)

        #expect(merged.languageDetection == .detected("en"))
        #expect(merged.hasUnsureTrack == true)
    }

    @Test("tracks that all read cleanly leave the merged transcript unmarked, and the mark survives a save")
    func mergeLeavesCleanTracksUnmarked() throws {
        let clean = ConversationMerge.merge([
            part("Alice", [line(0, 0, 5, "Alice talks at length here.")], detection: .detected("en")),
            part("Bob", [line(0, 5, 6, "Hm.")]),
        ], levels: nil)
        var marked = clean
        marked.hasUnsureTrack = true
        let reloaded = try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(marked))

        #expect(clean.hasUnsureTrack == nil)
        #expect(reloaded.hasUnsureTrack == true)
    }

    @Test("a voice leaking into the other microphone is dropped, two people talking at once are both kept, and a louder track with no words of its own drops nothing")
    func leaksAreDroppedCrosstalkIsKept() {
        let alice = levels([(2, -20), (2, -20), (2, -38), (1, -40)])
        let bob = levels([(2, -40), (2, -21), (2, -20), (1, -20)])
        let merged = ConversationMerge.merge([
            part("Alice", [
                line(0, 0, 2, "Alice talks."),
                line(1, 2, 4, "Alice over Bob."),
                line(2, 4, 6, "Bob talks."),
                line(3, 6, 7, "Alice aside."),
            ]),
            part("Bob", [
                line(0, 0, 2, "Alice talks."),
                line(1, 2, 4, "Bob over Alice."),
                line(2, 4, 6, "Bob talks."),
            ]),
        ], levels: TrackLevels(tracks: [alice, bob]))

        #expect(said(merged) == ["Alice: Alice talks.", "Alice: Alice over Bob.", "Bob: Bob over Alice.", "Bob: Bob talks.", "Alice: Alice aside."])
    }

    @Test("Alice's soft aside under a long line of Bob's stays, since Bob's line doesn't say its words")
    func aSoftAsideUnderALongLineStays() {
        let alice = levels([(2, -20), (2, -20), (2, -38), (1, -40)])
        let bob = levels([(2, -40), (2, -21), (2, -20), (1, -20)])
        let merged = ConversationMerge.merge([
            part("Alice", [
                line(0, 0, 2, "Alice talks."),
                line(1, 2, 4, "Alice over Bob."),
                line(2, 4, 6, "Bob talks."),
                line(3, 6, 7, "Alice aside."),
            ]),
            part("Bob", [
                line(0, 0, 2, "Alice talks."),
                line(1, 2, 4, "Bob over Alice."),
                line(2, 4, 7, "Bob talks."),
            ]),
        ], levels: TrackLevels(tracks: [alice, bob]))

        #expect(said(merged) == ["Alice: Alice talks.", "Alice: Alice over Bob.", "Bob: Bob over Alice.", "Bob: Bob talks.", "Alice: Alice aside."])
    }

    @Test("Alice's short line inside Bob's turn stays when its segment runs well past her words into his bleed")
    func aShortLineWithLooseEdgesStays() {
        let alice = levels([(2.8, -32), (0.4, -20), (2.8, -32), (0.5, -60), (1.5, -20)])
        let bob = levels([(6, -20), (0.5, -60), (1.5, -32)])
        let merged = ConversationMerge.merge([
            part("Alice", [line(0, 2, 4, "Okay, sure."), line(1, 6.5, 8, "Then we agree.")]),
            part("Bob", [line(0, 0, 6, "So the plan is to ship it on Friday and then rest.")]),
        ], levels: TrackLevels(tracks: [alice, bob]))

        #expect(said(merged) == ["Bob: So the plan is to ship it on Friday and then rest.", "Alice: Okay, sure.", "Alice: Then we agree."])
    }

    @Test("a leaked copy goes only when it says every word of its line, case, punctuation and apostrophes aside; one with a word heard wrong stays beside it")
    func aCopyGoesOnlyWhenEveryWordRepeats() {
        let alice = levels([(3, -20), (0.5, -60), (1.5, -35), (0.5, -60), (0.5, -20), (0.5, -60), (3, -20)])
        let bob = levels([(3, -35), (0.5, -60), (1.5, -20), (0.5, -60), (0.5, -35), (0.5, -60), (3, -35)])
        let merged = ConversationMerge.merge([
            part("Alice", [
                line(0, 0, 3, "It's ready, we ship on Friday."), line(1, 3.5, 5, "Sounds good to me."), line(2, 5.5, 6, "Right."),
                line(3, 6.5, 9.5, "We ship it on Friday then."),
            ]),
            part("Bob", [
                line(0, 0, 3, "its ready. We ship on friday"), line(1, 3.5, 5, "Sounds good to me."), line(2, 5.5, 6, "Bright."),
                line(3, 6.5, 9.5, "We chip it on Friday then."),
            ]),
        ], levels: TrackLevels(tracks: [alice, bob]))

        #expect(said(merged) == [
            "Alice: It's ready, we ship on Friday.", "Bob: Sounds good to me.", "Alice: Right.", "Bob: Bright.",
            "Alice: We ship it on Friday then.", "Bob: We chip it on Friday then.",
        ])
    }

    @Test("a real line that says some of the covering line's words stays: Alice's soft no under Bob's turn, and her short line inside it")
    func aLineThatEchoesTheOtherStays() {
        let aside = ConversationMerge.merge([
            part("Alice", [line(0, 0, 2, "Alice talks."), line(1, 2, 4, "Alice over Bob."), line(2, 4, 6, "Bob talks."), line(3, 6, 7, "No, I don't think so.")]),
            part("Bob", [line(0, 0, 2, "Alice talks."), line(1, 2, 4, "Bob over Alice."), line(2, 4, 7, "I think so too, the numbers were good.")]),
        ], levels: TrackLevels(tracks: [
            levels([(2, -20), (2, -20), (2, -38), (1, -40)]), levels([(2, -40), (2, -21), (2, -20), (1, -20)]),
        ]))
        let inside = ConversationMerge.merge([
            part("Alice", [line(0, 2, 4, "Not on Friday."), line(1, 6.5, 8, "Then we agree.")]),
            part("Bob", [line(0, 0, 6, "So we ship it on Friday if the tests pass.")]),
        ], levels: TrackLevels(tracks: [
            levels([(2.8, -32), (0.4, -20), (2.8, -32), (0.5, -60), (1.5, -20)]), levels([(6, -20), (0.5, -60), (1.5, -32)]),
        ]))

        #expect(said(aside).last == "Alice: No, I don't think so.")
        #expect(said(inside) == ["Bob: So we ship it on Friday if the tests pass.", "Alice: Not on Friday.", "Alice: Then we agree."])
    }

    @Test("a host who asks two short questions keeps them, and the thirty lines of the guest's that leaked into the host's microphone go")
    func aQuietHostLosesTheLeakedCopies() {
        let answers = (0..<30).map { line($0, 1.5 + 2 * Double($0), 3 + 2 * Double($0), "This is part \($0) of my long answer.") }
        let host = levels([(1, -20), (0.5, -60)] + Array(repeating: [(1.5, -35), (0.5, -60)], count: 30).flatMap { $0 } + [(1, -20)])
        let guest = levels([(1, -35), (0.5, -60)] + Array(repeating: [(1.5, -20), (0.5, -60)], count: 30).flatMap { $0 } + [(1, -35)])
        let merged = ConversationMerge.merge([
            part("Host", [line(0, 0, 1, "What brought you here?")] + answers + [line(31, 61.5, 62.5, "And what comes next?")]),
            part("Guest", answers),
        ], levels: TrackLevels(tracks: [host, guest]))

        #expect(said(merged) == ["Host: What brought you here?"] + answers.map { "Guest: \($0.text)" } + ["Host: And what comes next?"])
    }

    @Test("a panel of eight equal talkers on eight microphones that each hear everyone keeps every line once, under its speaker")
    func anEightTrackPanelKeepsEachLineOnce() {
        let speakers = (0..<8).map { "Speaker \($0 + 1)" }
        let turns = speakers.indices.map { line($0, 2 * Double($0), 2 * Double($0) + 2, "\(speakers[$0]) makes point \($0 + 1).") }
        func syllables(_ loud: Double) -> [(seconds: Double, decibels: Double)] {
            Array(repeating: [(0.05, loud), (0.05, loud - 8)], count: 20).flatMap { $0 }
        }
        let tracks = speakers.indices.map { mic in
            levels(speakers.indices.flatMap { talker in syllables(talker == mic ? -20 : -35) })
        }
        let merged = ConversationMerge.merge(
            speakers.indices.map { part(speakers[$0], turns) },
            levels: TrackLevels(tracks: tracks)
        )

        #expect(said(merged) == turns.indices.map { "\(speakers[$0]): \(turns[$0].text)" })
    }

    @Test("a one-second laugh on Bob's microphone during Alice's three-second sentence keeps her line under her, and his leaked copy of it goes")
    func aBurstOnTheOtherMicKeepsTheLine() {
        let alice = levels([(1, -20), (1, -17.5), (1, -20)])
        let bob = levels([(1, -38), (1, -3), (1, -38)])
        let merged = ConversationMerge.merge([
            part("Alice", [line(0, 0, 3, "Here is my whole point.")]),
            part("Bob", [line(0, 0, 3, "Here is my whole point.")]),
        ], levels: TrackLevels(tracks: [alice, bob]))

        #expect(said(merged) == ["Alice: Here is my whole point."])
    }

    @Test("a laugh on Bob's microphone through most of Alice's line keeps her line under her, and his copy stays beside it")
    func aLoudSoundOverMostOfALineKeepsIt() {
        let alice = levels([(2, -17.5), (1, -20)])
        let bob = levels([(2, -3), (1, -38)])
        let merged = ConversationMerge.merge([
            part("Alice", [line(0, 0, 3, "Here is my whole point.")]),
            part("Bob", [line(0, 0, 3, "Here is my whole point.")]),
        ], levels: TrackLevels(tracks: [alice, bob]))

        #expect(said(merged) == ["Alice: Here is my whole point.", "Bob: Here is my whole point."])
    }

    @Test("Alice's short interjection, said at her usual level, stays inside Bob's turn twelve decibels louder on his microphone")
    func crosstalkAtDifferentLevelsKeepsBoth() {
        let alice = levels([(1.5, -26), (1, -19), (1.5, -26)])
        let bob = levels([(4, -8)])
        let merged = ConversationMerge.merge([
            part("Alice", [line(0, 1.5, 2.5, "Wait, no.")]),
            part("Bob", [line(0, 0, 4, "So the plan is to ship it on Friday.")]),
        ], levels: TrackLevels(tracks: [alice, bob]))

        #expect(merged.segments.map(\.text) == ["So the plan is to ship it on Friday.", "Wait, no."])
        #expect(merged.segments.map(\.speaker) == ["Bob", "Alice"])
    }

    @Test("a quiet speaker who reaches the next, hotter microphone louder than her own keeps her line, and its copy there goes")
    func aQuietVoiceOnAHotMicStaysItsOwn() {
        let alice = levels([(2, -35), (2, -53)])
        let bob = levels([(2, -24), (2, -6)])
        let merged = ConversationMerge.merge([
            part("Alice", [line(0, 0, 2, "I think we should wait.")]),
            part("Bob", [line(0, 0, 2, "I think we should wait."), line(1, 2, 4, "Then let's wait.")]),
        ], levels: TrackLevels(tracks: [alice, bob]))

        #expect(said(merged) == ["Alice: I think we should wait.", "Bob: Then let's wait."])
    }

    @Test("a line led only by a track whose covering line is itself led stays, since a led line never vouches; and a led line holding a word its cover never says stays whole")
    func aLeakedCopyNeverVouches() {
        let alice = levels([(2, -31), (4, -20)])
        let bob = levels([(2, -15), (4, -38)])
        let merged = ConversationMerge.merge([
            part("Alice", [line(0, 0, 2, "Mm, right."), line(1, 2, 6, "And the second thing is this.")]),
            part("Bob", [line(0, 0, 6, "Ha, and the second thing is this.")]),
        ], levels: TrackLevels(tracks: [alice, bob]))

        #expect(said(merged) == ["Alice: Mm, right.", "Bob: Ha, and the second thing is this.", "Alice: And the second thing is this."])
    }

    @Test("windows stay on time at 22.05 kHz: fifty seconds make a thousand windows")
    func windowsFollowTheClock() {
        let rate = 22_050.0
        var builder = TrackLevels.Builder(sampleRate: rate, tracks: 1)
        let second = [Float](repeating: 0.1, count: Int(rate))
        for _ in 0..<50 { second.withUnsafeBufferPointer { builder.add([$0]) } }

        #expect(builder.levels.tracks.first?.count == 1_000)
    }

    @Test("the title is the shared folder as the Finder shows it, else the first file's name")
    func titles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("parola-title-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("2026:11")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ConversationTracks.title(for: [folder.appendingPathComponent("a.wav"), folder.appendingPathComponent("b.wav")]) == "2026/11")
        #expect(ConversationTracks.title(for: [root.appendingPathComponent("Intro.wav"), folder.appendingPathComponent("b.wav")]) == "Intro")
    }

    @Test("the same file twice is refused, however its path is spelled: through a link once the files are read, and by the run")
    func sameFileTwice() async throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let link = scratch.folder.appendingPathComponent("again.wav")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: scratch.alice)
        let linked = [ConversationTrack(url: scratch.alice, speaker: "Alice"), ConversationTrack(url: link, speaker: "Bob")]
        let session = try await scratch.session(TrackStub(lines: Scratch.lines))

        #expect(ConversationTracks.problem(in: linked, files: ConversationTracks.resolvedFiles(of: linked.map(\.url))) == .sameFile("alice.wav"))
        #expect(ConversationTracks.problem(in: [linked[0], ConversationTrack(url: URL(fileURLWithPath: scratch.folder.path + "/./alice.wav"), speaker: "Bob")])
            == .sameFile("alice.wav"))
        #expect(ConversationTracks.problem(in: scratch.tracks, files: ConversationTracks.resolvedFiles(of: scratch.tracks.map(\.url))) == nil)
        await #expect(throws: ConversationTracks.Problem.sameFile("alice.wav")) {
            try await ConversationTranscription.run(tracks: linked, options: Scratch.options, session: session, mixdown: nil)
        }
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
        #expect(mixed.rms(channel: 0, from: 0.5, to: 1.5) > 0.1)
        #expect(mixed.rms(channel: 0, from: 2.5, to: 3.5) > 0.1)
        #expect(mixed.rms(channel: 0, from: 4.5, to: 5.2) > 0.1)
        #expect(levels.tracks.count == 3)
        #expect(levels.tracks.allSatisfy { abs(Double($0.count) * TrackLevels.window - 5.5) < 0.06 })
    }

    @Test("a mixdown cancelled before its first chunk leaves no file behind")
    func cancelledMixdownLeavesNothing() throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let target = scratch.folder.appendingPathComponent("mix.m4a")

        #expect(throws: CancellationError.self) {
            try ConversationMixdown.mix(scratch.tracks, into: target, isCancelled: { true })
        }
        #expect(scratch.leftovers.isEmpty)
    }

    @Test("a conversation of 16 kHz tracks lands, its mix written at 44.1 kHz")
    func lowRateTracksLand() async throws {
        let scratch = try Scratch(rate: 16_000)
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let session = try await scratch.session(TrackStub(lines: Scratch.lines))
        let target = scratch.folder.appendingPathComponent("mix.m4a")

        let transcript = try await ConversationTranscription.run(tracks: scratch.tracks, options: Scratch.options, session: session, mixdown: target)

        #expect(transcript.segments.map(\.speaker) == ["Alice", "Bob"])
        let mixed = try AVAudioFile(forReading: target)
        #expect(mixed.fileFormat.sampleRate == 44_100)
        #expect(abs(Double(mixed.length) / mixed.fileFormat.sampleRate - 4) < 0.01)
    }

    @Test("a track the mix can't open fails the run before any track is transcribed, and names it")
    func unreadableTrackFailsFirst() async throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        try Data("not audio".utf8).write(to: scratch.bob)
        let stub = TrackStub(lines: Scratch.lines)
        let session = try await scratch.session(stub)

        let failure = await #expect(throws: ConversationTrackFailure.self) {
            try await ConversationTranscription.run(
                tracks: scratch.tracks, options: Scratch.options, session: session,
                mixdown: scratch.folder.appendingPathComponent("mix.m4a")
            )
        }
        #expect(failure?.track.speaker == "Bob")
        #expect(await stub.asked.isEmpty)
    }

    @Test("a track whose file fails fails the whole run and names that track; a model or engine failure is passed on as it is")
    func onlyFileFailuresNameTheTrack() async throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let fileFailure = try await scratch.session(TrackStub(
            lines: Scratch.lines, failing: ["bob.wav": .unreadableFile(name: "bob.wav", reason: nil)]
        ))
        let engineFailure = try await scratch.session(TrackStub(lines: Scratch.lines, failing: ["bob.wav": .engineLoadFailed("no engine")]))

        let failure = await #expect(throws: ConversationTrackFailure.self) {
            try await ConversationTranscription.run(tracks: scratch.tracks, options: Scratch.options, session: fileFailure, mixdown: nil)
        }
        #expect(failure?.track.speaker == "Bob")
        #expect(failure?.description.contains("bob.wav") == true)
        let passedOn = await #expect(throws: ParolaError.self) {
            try await ConversationTranscription.run(tracks: scratch.tracks, options: Scratch.options, session: engineFailure, mixdown: nil)
        }
        guard case .engineLoadFailed? = passedOn else {
            Issue.record("expected the engine's own failure, got \(String(describing: passedOn))")
            return
        }
    }

    @Test("a track the transcription read through a decoded copy goes into the mix from that copy",
          .enabled(if: MediaConversion.ffmpegPath() != nil))
    func decodedCopyFeedsTheMix() async throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let fixture = try #require(Bundle.module.url(forResource: "oversized-aac-packet", withExtension: "m4a"))
        let anna = scratch.folder.appendingPathComponent("anna.m4a")
        try FileManager.default.copyItem(at: fixture, to: anna)
        let session = try await scratch.session(TrackStub(lines: ["anna": [line(0, 0.2, 1.8, "Hello.")]], reads: true))
        let target = scratch.folder.appendingPathComponent("mix.m4a")

        let transcript = try await ConversationTranscription.run(
            tracks: [ConversationTrack(url: anna, speaker: "Anna"), ConversationTrack(url: scratch.bob, speaker: "Bob")],
            options: Scratch.options, session: session, mixdown: target
        )

        #expect(transcript.segments.map(\.speaker) == ["Anna"])
        #expect(FileManager.default.fileExists(atPath: target.path))
    }

    @Test("a track only ffmpeg reads fails the run before any track is transcribed when ffmpeg isn't installed, and names it")
    func aTrackNeedingFFmpegFailsFirst() async throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let bob = scratch.folder.appendingPathComponent("bob.mkv")
        try Data("matroska".utf8).write(to: bob)
        let stub = TrackStub(lines: Scratch.lines)
        let session = try await scratch.session(stub, ffmpeg: { nil })
        let folder = scratch.folder.appendingPathComponent("job")

        let failure = await #expect(throws: ConversationTrackFailure.self) {
            try await ConversationTranscription.run(
                tracks: [ConversationTrack(url: scratch.alice, speaker: "Alice"), ConversationTrack(url: bob, speaker: "Bob")],
                options: Scratch.options, session: session, mixdown: folder.appendingPathComponent("mix.m4a")
            )
        }
        #expect(failure?.track.speaker == "Bob")
        guard case .unreadableFile(_, let reason)? = failure?.underlying as? ParolaError else {
            Issue.record("expected an unreadable file, got \(String(describing: failure?.underlying))")
            return
        }
        #expect(reason == FixedFailureText.fileNeedsFFmpeg)
        #expect(await stub.asked.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("a track whose file never opens fails the run at the session's read deadline, names it, and no track is transcribed", .timeLimit(.minutes(1)))
    func aStalledTrackTimesOut() async throws {
        let scratch = try Scratch()
        let bob = try scratch.stalledTrack("bob.wav.pipe")
        let stuck = backstop(bob)
        defer {
            stuck.cancel()
            letGo(of: bob)
            try? FileManager.default.removeItem(at: scratch.folder)
        }
        let stub = TrackStub(lines: Scratch.lines)
        let session = try await scratch.session(stub, deadline: .milliseconds(300))
        let folder = scratch.folder.appendingPathComponent("job")

        let failure = await #expect(throws: ConversationTrackFailure.self) {
            try await ConversationTranscription.run(
                tracks: [ConversationTrack(url: scratch.alice, speaker: "Alice"), ConversationTrack(url: bob, speaker: "Bob")],
                options: Scratch.options, session: session, mixdown: folder.appendingPathComponent("mix.m4a")
            )
        }
        #expect(failure?.track.speaker == "Bob")
        guard case .fileReadTimedOut? = failure?.underlying as? ParolaError else {
            Issue.record("expected a read that timed out, got \(String(describing: failure?.underlying))")
            return
        }
        #expect(await stub.asked.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("each track's checks get the whole read deadline: two slow tracks that together run past it still go through", .timeLimit(.minutes(1)))
    func eachTrackGetsTheWholeDeadline() async throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let tracks = try ["Alice", "Bob"].map { name in
            let url = scratch.folder.appendingPathComponent("\(name.lowercased()).mkv")
            try Data("matroska".utf8).write(to: url)
            return ConversationTrack(url: url, speaker: name)
        }
        let decoded = try [scratch.alice, scratch.bob].map { source in
            let folder = scratch.folder.appendingPathComponent("decoded-\(source.lastPathComponent)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: copy)
            return copy
        }
        let clock = TestClock()
        let check = SlowCheck()
        let preflight = ConversationTranscription.Preflight(deadline: .seconds(10), clock: clock, ffmpeg: { check.pass() })

        let run = Task {
            try await ConversationTranscription.run(
                tracks: tracks, options: Scratch.options, mixdown: nil, preflight: preflight, progress: nil, stage: nil
            ) { call in
                let index = call.source.url == tracks[0].url ? 0 : 1
                call.keepsReadCopy(decoded[index])
                return Transcript(segments: Scratch.lines[decoded[index].lastPathComponent] ?? [], language: "en", modelName: "stub")
            }
        }
        await check.entered.wait(atLeast: 1, "Alice's check")
        await clock.waitForSleeper()
        clock.advance(by: .seconds(7))
        check.letGo()
        await check.entered.wait(atLeast: 2, "Bob's check")
        await clock.waitForSleeper()
        clock.advance(by: .seconds(7))
        check.letGo()

        let transcript = try await run.value
        #expect(transcript.segments.map(\.speaker) == ["Alice", "Bob"])
    }

    @Test("a cancel while a track's file won't open ends the run at once, the read still parked", .timeLimit(.minutes(1)))
    func aCancelEndsAStalledCheck() async throws {
        let scratch = try Scratch()
        let bob = try scratch.stalledTrack("bob.wav.pipe")
        let stuck = backstop(bob)
        defer {
            stuck.cancel()
            try? FileManager.default.removeItem(at: scratch.folder)
        }
        let stub = TrackStub(lines: Scratch.lines)
        let session = try await scratch.session(stub, deadline: .seconds(600))

        let run = Task {
            try await ConversationTranscription.run(
                tracks: [ConversationTrack(url: scratch.alice, speaker: "Alice"), ConversationTrack(url: bob, speaker: "Bob")],
                options: Scratch.options, session: session, mixdown: scratch.folder.appendingPathComponent("job/mix.m4a")
            )
        }
        let writer = try #require(await writerOnceRead(bob))
        defer { close(writer) }
        run.cancel()

        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(await stub.asked.isEmpty)
    }

    @Test("a run whose folder was taken while its tracks ran makes it again for the mix, and lands")
    func theMixMakesItsFolderAgain() async throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let folder = scratch.folder.appendingPathComponent("job")
        let session = try await scratch.session(TrackStub(lines: Scratch.lines, removing: ["bob.wav": folder]))

        let transcript = try await ConversationTranscription.run(
            tracks: scratch.tracks, options: Scratch.options, session: session, mixdown: folder.appendingPathComponent("mix.m4a")
        )

        #expect(transcript.segments.map(\.speaker) == ["Alice", "Bob"])
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("mix.m4a").path))
    }

    @Test("a sweep from another process while the tracks still transcribe leaves the run's folder, however long it sat quiet")
    func aSweepLeavesARunningConversation() async throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let temp = scratch.folder.appendingPathComponent("temp")
        let folder = temp.appendingPathComponent(ConversationScratch.appPrefix + UUID().uuidString)
        let stub = TrackStub(lines: Scratch.lines, holding: ["bob.wav"])
        let session = try await scratch.session(stub)

        let run = Task {
            try await ConversationTranscription.run(
                tracks: scratch.tracks, options: Scratch.options, session: session, mixdown: folder.appendingPathComponent("mix.m4a")
            )
        }
        await stub.held.wait(atLeast: 1, "the second track to start")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: folder.path)
        await ConversationScratch.sweep(in: temp, prefix: ConversationScratch.appPrefix)

        #expect(FileManager.default.fileExists(atPath: folder.path))
        run.cancel()
        _ = try? await run.value
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("a sweep takes a folder left quiet for ten minutes and leaves a fresh one, a kept one, one a run holds, and another front end's")
    func sweepLeavesWhatIsInUse() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("parola-sweep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        func folder(_ prefix: String, age: TimeInterval) throws -> URL {
            let url = temp.appendingPathComponent(prefix + UUID().uuidString)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let file = url.appendingPathComponent("Show.m4a")
            try Data("mix".utf8).write(to: file)
            let date = Date().addingTimeInterval(-age)
            for item in [file, url] { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: item.path) }
            return url
        }
        let stale = try folder(ConversationScratch.appPrefix, age: 3600)
        let fresh = try folder(ConversationScratch.appPrefix, age: 10)
        let kept = try folder(ConversationScratch.appPrefix, age: 3600)
        let held = try folder(ConversationScratch.appPrefix, age: 3600)
        let commandLine = try folder(ConversationScratch.commandLinePrefix, age: 3600)
        let mcp = try folder(ConversationScratch.mcpPrefix, age: 3600)
        let hold = try #require(ConversationScratch.hold(held))
        func left() -> Set<String> { Set(((try? FileManager.default.contentsOfDirectory(atPath: temp.path)) ?? [])) }

        await ConversationScratch.sweep(in: temp, prefix: ConversationScratch.appPrefix, keeping: [kept.lastPathComponent])
        #expect(left() == Set([fresh, kept, held, commandLine, mcp].map(\.lastPathComponent)))
        #expect(!left().contains(stale.lastPathComponent))

        hold.release()
        await ConversationScratch.sweep(in: temp, prefix: ConversationScratch.appPrefix, keeping: [kept.lastPathComponent])
        await ConversationScratch.sweep(in: temp, prefix: ConversationScratch.mcpPrefix)
        #expect(left() == Set([fresh, kept, commandLine].map(\.lastPathComponent)))
    }

    @Test("a run cancelled on its second track stops there with a cancel")
    func cancelledRunStops() async throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let stub = TrackStub(lines: Scratch.lines, holding: ["bob.wav"])
        let session = try await scratch.session(stub)

        let run = Task {
            try await ConversationTranscription.run(
                tracks: scratch.tracks, options: Scratch.options, session: session, mixdown: scratch.folder.appendingPathComponent("mix.m4a")
            )
        }
        await stub.held.wait(atLeast: 1, "the second track to start")
        run.cancel()

        await #expect(throws: CancellationError.self) { try await run.value }
    }

    @Test("a run cancelled while it writes the mix leaves neither the file nor the folder made for it")
    func cancelDuringTheMixLeavesNothing() async throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let session = try await scratch.session(TrackStub(lines: Scratch.lines))
        let folder = scratch.folder.appendingPathComponent("job")
        let hold = MixHold()

        let run = Task {
            try await ConversationTranscription.run(
                tracks: scratch.tracks, options: Scratch.options, session: session,
                mixdown: folder.appendingPathComponent("mix.m4a"), afterMixChunk: { hold.chunkWritten() }
            )
        }
        await hold.chunks.wait(atLeast: 1, "the mix's first chunk")
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("mix.m4a").path))
        run.cancel()
        hold.letGo()

        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("a mix that fails partway leaves neither the file nor the folder made for it")
    func failureDuringTheMixLeavesNothing() async throws {
        struct DiskFull: Error {}
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let session = try await scratch.session(TrackStub(lines: Scratch.lines))
        let folder = scratch.folder.appendingPathComponent("job")

        await #expect(throws: DiskFull.self) {
            try await ConversationTranscription.run(
                tracks: scratch.tracks, options: Scratch.options, session: session,
                mixdown: folder.appendingPathComponent("mix.m4a"), afterMixChunk: { throw DiskFull() }
            )
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("a queued conversation is one job: one transcript under both speakers, its mixdown where the job says, progress and stages across the tracks")
    func queueRunsAConversationAsOneJob() async throws {
        let scratch = try Scratch()
        defer { try? FileManager.default.removeItem(at: scratch.folder) }
        let session = try await scratch.session(TrackStub(lines: Scratch.lines))
        let job = BatchJob(url: scratch.folder.appendingPathComponent("Chat.m4a"), tracks: scratch.tracks)

        let events = await BatchQueue(session: session).process(jobs: [job], options: Scratch.options)
        var transcript: Transcript?
        var fractions: [Double] = []
        var stages: [TranscribeStage] = []
        var failure: String?
        for await event in events {
            switch event {
            case .completed(_, let finished): transcript = finished
            case .progress(_, let fraction): fractions.append(fraction)
            case .stage(_, let stage): stages.append(stage)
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
        #expect(stages.last == .mixingTracks)
    }
}

@Suite("Conversation marks in a bundle's manifest")
struct ConversationManifestTests {
    @Test("an entry made from tracks keeps its speakers in the manifest, and a manifest without them still loads")
    func speakersRoundTrip() throws {
        var manifest = ParolaDocument.Manifest(originalAudioName: "mix.m4a", modelName: "m", language: "en")
        manifest.conversationSpeakers = ["Anna", "Marco"]
        let data = try JSONEncoder().encode(manifest)
        #expect(try JSONDecoder().decode(ParolaDocument.Manifest.self, from: data).conversationSpeakers == ["Anna", "Marco"])

        let old = #"{"version":2,"createdAt":0,"originalAudioName":"a.wav","modelName":"m","language":"en","source":"file"}"#
        let loaded = try JSONDecoder().decode(ParolaDocument.Manifest.self, from: Data(old.utf8))
        #expect(loaded.conversationSpeakers == nil)
        #expect(loaded.originalAudioName == "a.wav")
    }
}
