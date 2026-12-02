import AVFoundation
import Foundation
import Testing
import os
@preconcurrency import WhisperKit
@testable import ParolaCore

private let rate = WhisperKit.sampleRate
private let folded = "Point, good point."

/// Whisper on a line it loops on: greedy, it repeats the phrase; allowed retries, the last one comes back empty.
private final class LoopingWhisper: Sendable {
    static let loop = " Point, good point, good point, good point, good point, good point, good point."
    let greedyDecodes = Awaitable(0)
    let decodes = Awaitable(0)

    func segments(_ samples: [Float], _ options: DecodingOptions) -> [TranscriptionSegment] {
        decodes.increment()
        let start = options.clipTimestamps.first ?? 0
        let end = Float(samples.count) / Float(rate)
        guard options.temperatureFallbackCount == 0 else {
            return [TranscriptionSegment(start: start, end: end, text: "", temperature: 0.4)]
        }
        greedyDecodes.increment()
        return [TranscriptionSegment(start: start, end: end, text: Self.loop, temperature: 0, avgLogprob: -0.3, compressionRatio: 3.81)]
    }

    func decoder(_ lease: StreamingModelLease, _ options: TranscriptionOptions) -> StreamingRealtimeLoop.Decoder {
        .init(options: DecodingOptions(), transcribe: BlankFallbackRescue.rescuing { [self] samples, options, _ in
            TranscriptionResult(text: "", segments: segments(samples, options), language: "en", timings: TranscriptionTimings())
        })
    }
}

enum BlankFallbackFixture: String, CaseIterable, Sendable {
    case speech, quietSpeech, roomTone, digitalSilence

    /// Buffers of 100 ms: speech is a breath of room, then 300 ms of voice, over and over.
    func samples(seconds: Double) -> [Float] {
        let buffers = Int(seconds * 10)
        let (room, voice): (Float, Float) = switch self {
        case .speech: (0.001, 0.05)
        case .quietSpeech: (0.000_56, 0.003_55)
        case .roomTone: (0.000_56, 0.000_56)
        case .digitalSilence: (0, 0)
        }
        return (0..<buffers).flatMap { index in
            [Float](repeating: index.isMultiple(of: 4) ? room : voice, count: rate / 10)
        }
    }

    var holdsSpeech: Bool { self == .speech || self == .quietSpeech }
}

private func wav(_ samples: [Float]) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-blank-fallback-\(UUID().uuidString).wav")
    let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: 1, interleaved: false))
    let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
    buffer.frameLength = AVAudioFrameCount(samples.count)
    let channel = try #require(buffer.floatChannelData?[0])
    for (index, sample) in samples.enumerated() { channel[index] = sample }
    try file.write(from: buffer)
    return url
}

@Suite("Blank windows after a temperature fallback")
struct BlankFallbackRescueTests {
    @Test("a loop folds to one copy, words and all")
    func loopFoldsToOneCopy() {
        let plain = RepetitionLoop.collapsed([TranscriptionSegment(text: LoopingWhisper.loop)])
        #expect(plain.map(\.text) == [folded])

        var looped = TranscriptionSegment(text: LoopingWhisper.loop)
        looped.words = LoopingWhisper.loop.split(separator: " ").enumerated().map { index, word in
            .init(word: " \(word)", tokens: [], start: Float(index) * 0.4, end: Float(index) * 0.4 + 0.3, probability: 0.9)
        }
        let timed = RepetitionLoop.collapsed([looped])
        #expect(timed.map { $0.text.trimmingCharacters(in: .whitespaces) } == [folded])
        #expect(timed.first?.words?.map(\.start) == [0, 0.4, 0.8])
    }

    @Test("a file run lands the line its retries left blank, and only over speech", arguments: BlankFallbackFixture.allCases)
    func fileRun(_ fixture: BlankFallbackFixture) async throws {
        let samples = fixture.samples(seconds: 5.6)
        let whisper = LoopingWhisper()
        let options = WhisperKitTranscriber.decodingOptions(for: TranscriptionOptions(), pin: (language: "en", detectLanguage: false))
        let blank = TranscriptionResult(
            text: "", segments: whisper.segments(samples, options), language: "en", timings: TranscriptionTimings()
        )
        let segments = try await WhisperKitTranscriber.segments(
            of: [blank], in: samples, options: options,
            energies: ProbeAudioExtractor.measure(samples: samples, sampleRate: Double(rate))
        ) { window, greedy in whisper.segments(window, greedy) }

        let url = try wav(samples)
        defer { try? FileManager.default.removeItem(at: url) }
        let landed = await TranscriptFinisher.finish(
            Transcript(segments: segments, language: "en", modelName: "test", sourceURL: url, durationSeconds: 5.6),
            engine: .whisperKit, options: TranscriptionOptions(), audioURL: url
        )
        #expect(landed.segments.map(\.text) == (fixture.holdsSpeech ? [folded] : []))
        #expect(whisper.greedyDecodes.value == (fixture.holdsSpeech ? 1 : 0))
    }

    @Test("a live take and a dictation land the line, and a silent take stays empty", arguments: [
        (StreamingPurpose.take, BlankFallbackFixture.speech), (.dictation, .speech), (.take, .quietSpeech), (.dictation, .roomTone),
    ])
    func streamingRun(_ purpose: StreamingPurpose, _ fixture: BlankFallbackFixture) async throws {
        let model = "openai_whisper-tiny"
        let store = ModelStore(modelsDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-blank-fallback-\(UUID().uuidString)"))
        try store.seedInstalledModel(model)
        let whisper = LoopingWhisper()
        let onBuffer = OSAllocatedUnfairLock<(@Sendable ([Float]) -> Void)?>(initialState: nil)
        let session = StreamingTranscriptionSession(
            modelStore: store, purpose: purpose, modelCache: StreamingModelCache.probing(CacheProbe()),
            capture: { _ in
                CaptionCapture(
                    requestPermission: { true }, deniedText: FixedFailureText.microphoneNotStarted,
                    start: { callback in onBuffer.withLock { $0 = callback } }, stop: {}
                )
            },
            makeDecoder: whisper.decoder
        )
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: model)) }
        let events = try #require(try await starting.value("the take to start"))

        let samples = fixture.samples(seconds: 3)
        let push = try #require(onBuffer.withLock { $0 })
        for start in stride(from: 0, to: samples.count, by: rate / 10) {
            push(Array(samples[start..<min(samples.count, start + rate / 10)]))
        }
        if fixture.holdsSpeech { await whisper.decodes.wait(atLeast: 1, "the take's audio to decode") }
        await session.stop()

        var finished: Transcript?
        for await event in events {
            if case .finished(let transcript) = event { finished = transcript }
        }
        #expect(finished?.segments.map(\.text) == (fixture.holdsSpeech ? [folded] : []))
    }

    /// it-fl-1 with 0 dB babble from the T53 bench, 3:25: one line looping on a word for fifteen seconds.
    private static let babbleLoop = " non mi sono mai " + Array(repeating: "stati", count: 80).joined(separator: " ") + " stat"

    @Test("a line looping past any sane count is cut to one copy, real repetition is left alone")
    func runawayLoopIsCut() {
        let cut = RepetitionLoop.cuttingRunaway(TranscriptionSegment(text: Self.babbleLoop))
        #expect(cut?.text == "non mi sono mai stati")
        for said in [" No, no, no, no.", " Sì, sì, sì, sì, sì, va bene.", " e non è stato evidente e non è stato evidente che",
                     " Can you hear me? Can you hear me? Can you hear me?", " Point, good point, good point."] {
            #expect(RepetitionLoop.cuttingRunaway(TranscriptionSegment(text: said)) == nil)
        }
    }

    @Test("a looping line is decoded again on its own, and stays cut when the second decode loops too or retries are off")
    func runawayLoopIsDecodedAgain() async throws {
        let samples = BlankFallbackFixture.speech.samples(seconds: 16)
        let looping = TranscriptionSegment(start: 0.5, end: 15.7, text: Self.babbleLoop, temperature: 1, avgLogprob: -0.4)
        let options = WhisperKitTranscriber.decodingOptions(for: TranscriptionOptions(), pin: (language: "it", detectLanguage: false))
        let clean = " non mi sono mai stati così vicini alla grotta."
        let again = try await BlankFallbackRescue.rescued([looping], in: samples, options: options) { window, greedy in
            #expect(greedy.temperatureFallbackCount == 0)
            return [TranscriptionSegment(start: 0, end: Float(window.count) / Float(rate), text: clean, avgLogprob: -0.3)]
        }
        #expect(again.map(\.text) == [clean])
        #expect(again.first.map { abs($0.start - 0.5) < 0.01 } == true)

        let loopsAgain = try await BlankFallbackRescue.rescued([looping], in: samples, options: options) { _, _ in [looping] }
        #expect(loopsAgain.map(\.text) == ["non mi sono mai stati"])

        var noRetries = options
        noRetries.temperatureFallbackCount = 0
        let decodes = Awaitable(0)
        let cut = try await BlankFallbackRescue.rescued([looping], in: samples, options: noRetries) { _, _ in
            decodes.increment()
            return []
        }
        #expect(cut.map(\.text) == ["non mi sono mai stati"])
        #expect(decodes.value == 0)
    }

    /// A recording that starts mid-sentence: the greedy decode wrote " ..." for its first 16 s and closed the window there.
    @Test("a window that wrote only an ellipsis over talk is decoded again without it; over a room it stays")
    func ellipsisOverTalkIsDecodedAgain() async throws {
        let ellipsis = 1097
        let options = WhisperKitTranscriber.decodingOptions(for: TranscriptionOptions(), pin: (language: "it", detectLanguage: false))
        let closed = TranscriptionSegment(
            start: 0, end: 16, text: " ...", tokens: [50258, 50274, 50360, 50365, ellipsis, 51165, 50257], temperature: 0, avgLogprob: -0.82
        )
        let said = " per verificare i modelli e poi si sarebbe da proseguire"
        let suppressed = OSAllocatedUnfairLock(initialState: [[Int]]())
        let decode: BlankFallbackRescue.Decode = { window, greedy in
            suppressed.withLock { $0.append(greedy.suppressTokens) }
            guard greedy.suppressTokens.contains(ellipsis) else { return [closed] }
            return [TranscriptionSegment(start: 0, end: Float(window.count) / Float(rate), text: said, avgLogprob: -0.57)]
        }
        let talk = SyntheticRoom.mixed(SyntheticRoom.talk(seconds: 16), SyntheticRoom.room(seconds: 16))
        let heard = try await BlankFallbackRescue.rescued([closed], in: talk, options: options, decode: decode)
        #expect(heard.map(\.text) == [said])
        let asked = suppressed.withLock { $0 }
        let held = asked.allSatisfy { $0.contains(ellipsis) }
        #expect(asked.count == 1 && held)

        suppressed.withLock { $0 = [] }
        let room = try await BlankFallbackRescue.rescued([closed], in: SyntheticRoom.room(seconds: 16), options: options, decode: decode)
        #expect(room.map(\.text) == [closed.text])
        let none = suppressed.withLock { $0.isEmpty }
        #expect(none)

        let thanks = try await BlankFallbackRescue.rescued([closed], in: talk, options: options) { _, _ in
            [TranscriptionSegment(start: 0, end: 2, text: " Grazie.", avgLogprob: -0.3)]
        }
        #expect(thanks.map(\.text) == [closed.text], "held back, a sign-off is all it wrote: the window stays as it was")
    }

    /// cs-it-en, live take of 2026-11-09 16:03, 77.44–84.44 s: the window ending at 97.4 s looped greedily, and the retry
    /// at T 0.6 wrote the next sentence's start over this one with a phrase twice.
    private static let retriedLoop = " l'ospedale ha seguito il protocollo di un'altra parte di una volta più forte di un'altra parte di un'altra parte della scuola."

    @Test("a retry that repeats itself is decoded again greedily or cut to one copy, and a greedy repeat is left alone")
    func retriedLoopIsDecodedAgain() async throws {
        let samples = BlankFallbackFixture.speech.samples(seconds: 8)
        let retried = TranscriptionSegment(start: 0.5, end: 7.5, text: Self.retriedLoop, temperature: 0.6, avgLogprob: -0.73)
        let options = WhisperKitTranscriber.decodingOptions(for: TranscriptionOptions(), pin: (language: "it", detectLanguage: false))
        let said = " Abbandonate l'isola e visitate il waterfront di Cologne di fronte."
        let again = try await BlankFallbackRescue.rescued([retried], in: samples, options: options) { window, greedy in
            #expect(greedy.temperatureFallbackCount == 0)
            return [TranscriptionSegment(start: 0, end: Float(window.count) / Float(rate), text: said, avgLogprob: -0.3)]
        }
        #expect(again.map(\.text) == [said])

        let unsure = try await BlankFallbackRescue.rescued([retried], in: samples, options: options) { _, _ in [] }
        #expect(unsure.map(\.text) == [
            "l'ospedale ha seguito il protocollo di un'altra parte di una volta più forte di un'altra parte della scuola."
        ])

        let decodes = Awaitable(0)
        let kept = [
            TranscriptionSegment(start: 0.5, end: 2, text: " No, no, no.", temperature: 0, avgLogprob: -0.2),
            TranscriptionSegment(start: 2, end: 5, text: " e non è stato evidente e non è stato evidente che", temperature: 0, avgLogprob: -0.3),
            TranscriptionSegment(start: 5, end: 7.5, text: " per godere delle viste migliori di un", temperature: 0.4, avgLogprob: -0.5),
        ]
        let left = try await BlankFallbackRescue.rescued(kept, in: samples, options: options) { _, _ in
            decodes.increment()
            return []
        }
        #expect(left.map(\.text) == kept.map(\.text))
        #expect(decodes.value == 0)
    }
}
