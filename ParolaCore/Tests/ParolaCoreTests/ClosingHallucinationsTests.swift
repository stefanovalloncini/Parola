import Clocks
import Foundation
import Testing
import ParolaTestSupport

@testable import ParolaCore

@Suite("Closing lines nobody said")
struct ClosingHallucinationsTests {
    private struct Probe: SegmentEnergyProbe {
        var silent: Range<Double> = 0..<0

        func windowEnergies() -> [Double] { [0.25, 0.2, 0.18, 0.22] }

        func energy(from start: Double, to end: Double) -> Double? { silent.contains(start) ? 0.003 : 0.2 }
    }

    private let speech = [
        TranscriptSegment(id: 0, start: 0, end: 6, text: "Questa metrica è robusta rispetto agli outlier"),
        TranscriptSegment(id: 1, start: 6, end: 11, text: "perché non eleva al quadrato le differenze."),
    ]

    @Test("the second copy of a line decoded over the same time goes, a repeat later on stays")
    func dropsOverlappingRepeat() {
        let segments = speech + [
            TranscriptSegment(id: 2, start: 593.18, end: 596.18, text: "Grazie a tutti."),
            TranscriptSegment(id: 3, start: 594.5, end: 597.5, text: "Grazie a tutti."),
            TranscriptSegment(id: 4, start: 700, end: 703, text: "Grazie a tutti."),
        ]
        let out = ClosingHallucinations.droppingOverlappingRepeats(segments)
        #expect(out.map(\.id) == [0, 1, 2, 4])
    }

    @Test("a line over silence at the end goes, with a stretched phrase over noise; silence and stretches before the end stay")
    func dropsTheClosingStretch() {
        let closed = speech + [TranscriptSegment(id: 2, start: 11, end: 12, text: "Grazie.")]
        #expect(ClosingHallucinations.dropped(from: closed, probe: Probe(silent: 11..<20), duration: 12) == speech)

        let stretched = speech + [TranscriptSegment(id: 2, start: 11, end: 37, text: "Grazie a tutti.")]
        #expect(ClosingHallucinations.dropped(from: stretched, probe: Probe(), duration: 37.5) == speech)
        #expect(ClosingHallucinations.dropped(from: stretched, probe: Probe(), duration: 120) == stretched)

        let pause = [
            TranscriptSegment(id: 0, start: 0, end: 6, text: "Questa metrica è robusta"),
            TranscriptSegment(id: 1, start: 6, end: 7, text: "Ok."),
            TranscriptSegment(id: 2, start: 7, end: 12, text: "perché non eleva al quadrato."),
        ]
        #expect(ClosingHallucinations.dropped(from: pause, probe: Probe(silent: 6..<7), duration: 12) == pause)
    }

    /// Loudness by stretch: the first that holds the asked span's start answers.
    private struct Room: SegmentEnergyProbe {
        var levels: [(Range<Double>, Double)]

        func windowEnergies() -> [Double] { [0.25, 0.2, 0.18, 0.22] }

        func energy(from start: Double, to end: Double) -> Double? {
            levels.first { $0.0.contains(start) }?.1 ?? 0.2
        }
    }

    @Test("a sign-off over a pause in the middle goes; one said, or running into the next line, stays")
    func dropsSignOffsInPauses() {
        // en-long-50m 0:24 (a padded line over the pause, the next chunk's line starting inside it), it-fl-2 0:23
        // (the tail of a clip, then a gap), AMI ES2004d 28:51 (quiet, said, running into the next line).
        let segments = [
            TranscriptSegment(id: 0, start: 14.0, end: 24.8, text: "the expense of preserving them with sugar"),
            TranscriptSegment(id: 1, start: 24.8, end: 48.2, text: "Thank you."),
            TranscriptSegment(id: 2, start: 26.4, end: 35.0, text: "he felt what the earth may possibly feel"),
            TranscriptSegment(id: 3, start: 35.0, end: 36.0, text: "Grazie."),
            TranscriptSegment(id: 4, start: 37.9, end: 44.0, text: "La lava del vulcano distrusse Goma."),
            TranscriptSegment(id: 5, start: 44.0, end: 45.1, text: "- Thank you."),
            TranscriptSegment(id: 6, start: 45.1, end: 47.9, text: "How did you find it?"),
            TranscriptSegment(id: 7, start: 50.0, end: 51.0, text: "Thank you."),
            TranscriptSegment(id: 8, start: 52.0, end: 58.0, text: "Next item on the agenda."),
        ]
        let probe = Room(levels: [(24.8..<26.4, 0), (35.0..<37.9, 0.004), (44.0..<45.1, 0.022), (50..<52, 0.12)])
        #expect(ClosingHallucinations.droppedStockLines(from: segments, probe: probe).map(\.id) == [0, 2, 4, 5, 6, 7, 8])
    }

    /// AMI ES2004d 26:55, a "Thank you." running into the next line that the alignment heard no word of.
    @Test("a sign-off with no duration goes wherever it sits, even running into the next line over sound")
    func dropsSignOffsNoWordOfWhichWasHeard() {
        let segments = [
            TranscriptSegment(id: 0, start: 1612.8, end: 1615.5, text: "That's today's"),
            TranscriptSegment(id: 1, start: 1615.5, end: 1615.5, text: "Thank you."),
            TranscriptSegment(id: 2, start: 1615.5, end: 1621.0, text: "kick off meeting."),
            TranscriptSegment(id: 3, start: 1621.0, end: 1622.0, text: "Thank you."),
            TranscriptSegment(id: 4, start: 1622.0, end: 1622.0, text: "kick"),
        ]
        #expect(ClosingHallucinations.droppedStockLines(from: segments, probe: Room(levels: [])).map(\.id) == [0, 2, 3, 4])
    }

    /// Lesson 16:15: a greedy window wrote "Okay." seven times, a second each, over a stretch of talk it didn't follow.
    @Test("a short line written again and again, a second a copy, keeps its first copy over the run; short repeats, pairs and copies apart stay")
    func dropsLoopedShortLines() {
        let loop = (0..<7).map { TranscriptSegment(id: 1 + $0, start: 975.62 + Double($0), end: 976.62 + Double($0), text: "Okay.") }
        let segments = [TranscriptSegment(id: 0, start: 974.62, end: 975.62, text: "Please.")] + loop
            + [TranscriptSegment(id: 8, start: 983.7, end: 988.46, text: "Hi to everybody.")]
        let collapsed = ClosingHallucinations.droppingLoopedRepeats(segments)
        #expect(collapsed.map(\.id) == [0, 1, 8])
        #expect(collapsed[1].start == 975.62 && abs(collapsed[1].end - 982.62) < 0.001, "the copy kept takes the run's time")

        let answers = [
            TranscriptSegment(id: 0, start: 961.54, end: 967.3, text: "So is there anyone from a company?"),
            TranscriptSegment(id: 1, start: 967.3, end: 968.3, text: "Yes."),
            TranscriptSegment(id: 2, start: 968.3, end: 969.3, text: "Yes."),
        ]
        #expect(ClosingHallucinations.droppingLoopedRepeats(answers) == answers)
        let apart = (0..<3).map { TranscriptSegment(id: $0, start: 10 + 3 * Double($0), end: 11 + 3 * Double($0), text: "Okay.") }
        #expect(ClosingHallucinations.droppingLoopedRepeats(apart) == apart)
        let said = [
            TranscriptSegment(id: 0, start: 12.0, end: 12.4, text: "No."),
            TranscriptSegment(id: 1, start: 12.4, end: 12.8, text: "No."),
            TranscriptSegment(id: 2, start: 12.8, end: 13.3, text: "No."),
            TranscriptSegment(id: 3, start: 20.0, end: 20.4, text: "One."),
            TranscriptSegment(id: 4, start: 20.4, end: 20.8, text: "One."),
            TranscriptSegment(id: 5, start: 20.8, end: 21.2, text: "One."),
        ]
        #expect(ClosingHallucinations.droppingLoopedRepeats(said) == said, "a word said again is short")
        let speakers = (0..<3).map {
            TranscriptSegment(id: $0, start: 30 + Double($0), end: 31 + Double($0), text: "Yes.", speaker: "Speaker \($0 + 1)")
        }
        #expect(ClosingHallucinations.droppingLoopedRepeats(speakers) == speakers, "three people answering")
        let sentences = (0..<3).map {
            TranscriptSegment(id: $0, start: 10 + 4 * Double($0), end: 14 + 4 * Double($0), text: "We start from the snapshot again.")
        }
        #expect(ClosingHallucinations.droppingLoopedRepeats(sentences) == sentences)
    }

    @Test("a stretched sign-off that runs into the next line only by its stretch goes over silence")
    func dropsStretchedSignOffsOverSilence() {
        let segments = [
            TranscriptSegment(id: 0, start: 8173.2, end: 8195.68, text: "Thank you."),
            TranscriptSegment(id: 1, start: 8195.7, end: 8197.0, text: "So we start again."),
        ]
        let probe = Room(levels: [(8173.2..<8176.2, 0.001)])
        #expect(ClosingHallucinations.droppedStockLines(from: segments, probe: probe).map(\.id) == [1])
    }

    private struct NoSound: SegmentEnergyProbe {
        func windowEnergies() -> [Double] { [0, 0, 0, 0] }
        func energy(from start: Double, to end: Double) -> Double? { 0 }
    }

    @Test("over a recording with no sound at all, every sign-off goes, timed or not, and the other lines are left to the rest")
    func dropsSignOffsOverDigitalSilence() {
        let timeless = [TranscriptSegment(id: 0, start: 90, end: 90, text: "Thank you.")]
        #expect(ClosingHallucinations.droppedStockLines(from: timeless, probe: NoSound()).isEmpty)
        #expect(ClosingHallucinations.dropped(from: timeless, probe: NoSound(), duration: 120).isEmpty)
        let timed = [
            TranscriptSegment(id: 0, start: 30, end: 32, text: "Thank you."),
            TranscriptSegment(id: 1, start: 32, end: 33, text: "Grazie."),
            TranscriptSegment(id: 2, start: 40, end: 44, text: "Somebody wrote this."),
        ]
        #expect(ClosingHallucinations.droppedStockLines(from: timed, probe: NoSound()).map(\.id) == [2])
    }

    /// A phone memo's room between stretches of talk: handling noise loud and long enough to pass for a word by loudness.
    @Test("a sign-off over a room with no voice in it goes, running into the next line or not; one said over talk stays")
    func dropsSignOffsOverRoomNoise() throws {
        let room = { (seconds: Double) in SyntheticRoom.room(seconds: seconds) }
        let talk = { (seconds: Double) in SyntheticRoom.mixed(SyntheticRoom.talk(seconds: seconds), SyntheticRoom.room(seconds: seconds)) }
        let audio = talk(6) + room(5) + talk(4) + room(25) + talk(7) + room(3) + talk(1) + room(9)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-room-sign-offs-\(UUID().uuidString).wav")
        try TestAudio.write(channels: [audio], sampleRate: SyntheticRoom.rate, to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let probe = try #require(AudioFileEnergyProbe(url: url))
        let segments = [
            TranscriptSegment(id: 0, start: 0, end: 6, text: "Questa metrica è robusta rispetto agli outlier"),
            TranscriptSegment(id: 1, start: 7, end: 10, text: "Grazie."),
            TranscriptSegment(id: 2, start: 10, end: 15, text: "perché non eleva al quadrato le differenze."),
            TranscriptSegment(id: 3, start: 20, end: 23, text: "Grazie."),
            TranscriptSegment(id: 4, start: 40, end: 46, text: "Allora ci vediamo la settimana prossima."),
            TranscriptSegment(id: 5, start: 46, end: 47, text: "Grazie."),
            TranscriptSegment(id: 6, start: 49.5, end: 51.5, text: "Grazie a tutti."),
        ]
        #expect(ClosingHallucinations.droppedStockLines(from: segments, probe: probe).map(\.id) == [0, 2, 4, 5, 6])
    }

    @Test("a closing line someone said is kept")
    func keepsARealClosingLine() {
        let spoken = speech + [TranscriptSegment(id: 2, start: 11, end: 12.5, text: "Grazie a tutti.")]
        #expect(ClosingHallucinations.dropped(from: spoken, probe: Probe(), duration: 12.5) == spoken)
    }

    private struct Noise: SegmentEnergyProbe {
        var voiced: Range<Double>

        func windowEnergies() -> [Double] { [0.25, 0.2, 0.18, 0.22] }

        func energy(from start: Double, to end: Double) -> Double? { 0.2 }

        func hasVoice(from start: Double, to end: Double) -> Bool? { voiced.contains(start) }
    }

    @Test("a sign-off over loud steady noise goes when no voice sits in it; one over speech stays")
    func dropsSignOffsOverNoiseWithoutVoice() {
        let closed = speech + [TranscriptSegment(id: 2, start: 11, end: 15, text: "Grazie.")]
        #expect(ClosingHallucinations.dropped(from: closed, probe: Noise(voiced: 0..<11), duration: 15) == speech)
        #expect(ClosingHallucinations.dropped(from: closed, probe: Noise(voiced: 11..<15), duration: 15) == closed)

        let middle = [
            speech[0],
            TranscriptSegment(id: 1, start: 6, end: 8, text: "Thank you."),
            TranscriptSegment(id: 2, start: 9, end: 14, text: "perché non eleva al quadrato."),
        ]
        #expect(ClosingHallucinations.droppedStockLines(from: middle, probe: Noise(voiced: 0..<6)).map(\.id) == [0, 2])
        #expect(ClosingHallucinations.droppedStockLines(from: middle, probe: Noise(voiced: 6..<8)).map(\.id) == [0, 1, 2])
    }
}

extension ClosingHallucinationsTests {
    @Test("outros in other languages go where no voice is under them and stay where one is, as the English and Italian ones do")
    func weighsOutrosInOtherLanguages() {
        let outros = ["ご視聴ありがとうございました", "Продолжение следует...", "اشتركوا في القناة", "Vielen Dank fürs Zuschauen!", "¡Gracias por ver!"]
        let lines = outros.enumerated().map { TranscriptSegment(id: $0, start: Double($0) * 10, end: Double($0) * 10 + 2, text: $1) }
        #expect(ClosingHallucinations.droppedStockLines(from: lines, probe: Noise(voiced: 100..<200)).isEmpty)
        #expect(ClosingHallucinations.droppedStockLines(from: lines, probe: Noise(voiced: 0..<100)) == lines)
    }
}

@Suite("A silent file's made-up sign-off")
struct SilentFileSignOffTests {
    private static func session(in dir: URL) async throws -> TranscriptionSession {
        let response = MockTranscriberResponse(
            segments: [TranscriptSegmentSeed(start: 30, end: 32, text: "Thank you."), TranscriptSegmentSeed(start: 90, end: 90, text: "Thank you.")],
            language: "en", modelName: "mock"
        )
        let registry = EngineRegistry()
        await registry.register(engineID: .whisperKit, capabilities: .whisperKitDefaults) { _ in
            MockTranscriber.make(response: response, clock: ImmediateClock())
        }
        let store = ModelStore(modelsDirectory: dir)
        try store.seedInstalledModel("openai_whisper-tiny")
        return TranscriptionSession(modelStore: store, registry: registry)
    }

    /// Two minutes of zeros: a file with no sound has no silence floor to measure a line against.
    private static func digitalSilence(in dir: URL) throws -> URL {
        try TestAudio.write(channels: [[Float](repeating: 0, count: 120 * 16_000)], sampleRate: 16_000, to: dir.appendingPathComponent("silence.wav"))
    }

    @Test("transcribed on its own, a file of digital silence comes back with no lines")
    func singleFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-silent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = try await Self.session(in: dir)

        let transcript = try await session.transcribe(
            source: FileAudioSource(url: try Self.digitalSilence(in: dir)), options: TranscriptionOptions(model: "openai_whisper-tiny")
        )
        await session.unloadModel()

        #expect(transcript.segments.isEmpty)
    }

    @Test("in a batch, a file of digital silence comes back with no lines")
    func inABatch() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-silent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = try await Self.session(in: dir)
        let queue = BatchQueue(session: session)

        var landed: [Transcript] = []
        for await event in await queue.process(jobs: [BatchJob(url: try Self.digitalSilence(in: dir))], options: TranscriptionOptions(model: "openai_whisper-tiny")) {
            if case .completed(_, let transcript) = event { landed.append(transcript) }
        }
        await session.unloadModel()

        #expect(landed.count == 1)
        #expect(landed.first?.segments.isEmpty == true)
    }
}
