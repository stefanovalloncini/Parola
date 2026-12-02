import Foundation
import os
import Testing
@preconcurrency import WhisperKit
@testable import ParolaCore

/// en-ls-1.street, the VAD chunk at 66.9 s as WhisperKit returned it, shifted to start at zero.
@Suite("Skipped opening rescue")
struct SkippedOpeningRescueTests {
    private static let timeTokenBegin = 50364
    private static let rate = WhisperKit.sampleRate

    private static func timestamp(_ seconds: Float) -> Int { timeTokenBegin + Int((seconds / 0.02).rounded()) }

    /// `<|20.00|> I see you can chill when you please.<|22.40|>`, stamped from the chunk's start.
    private static let skipped = TranscriptionSegment(
        seek: 0, start: 0, end: 22.4, text: " I see you can chill when you please.",
        tokens: [timestamp(20), 286, 536, 291, timestamp(22.4)], avgLogprob: -0.16, compressionRatio: 1.2
    )
    private static let heard = [
        TranscriptionSegment(start: 2, end: 7, text: " Mr and Mrs Houtersley have been seeing it to grow before tonight.", avgLogprob: -0.3),
        TranscriptionSegment(start: 7, end: 20, text: " And as Mirthus Hargrave is still absent", avgLogprob: -0.3),
    ]

    private final class Decoder: Sendable {
        let windows = OSAllocatedUnfairLock(initialState: [Int]())
        let reply: [TranscriptionSegment]
        init(reply: [TranscriptionSegment]) { self.reply = reply }
        func decode(_ window: [Float], _ options: DecodingOptions) -> [TranscriptionSegment] {
            windows.withLock { $0.append(window.count) }
            return reply
        }
    }

    private static let talk = SyntheticRoom.mixed(SyntheticRoom.talk(seconds: 22.4), SyntheticRoom.room(seconds: 22.4))

    private func rescued(
        _ samples: [Float], segment: TranscriptionSegment = skipped, reply: [TranscriptionSegment] = heard
    ) async throws -> (segments: [TranscriptionSegment], windows: [Int]) {
        let options = WhisperKitTranscriber.decodingOptions(for: TranscriptionOptions(), pin: (language: "en", detectLanguage: false))
        let decoder = Decoder(reply: reply)
        let out = try await SkippedOpeningRescue.rescued(
            [segment], in: samples, options: options, timeTokenBegin: Self.timeTokenBegin
        ) { window, greedy in decoder.decode(window, greedy) }
        return (out, decoder.windows.withLock { $0 })
    }

    @Test("a window that opened 20 s in over voice gets the 20 s decoded, and its line starts where it was spoken")
    func theSkippedSentenceComesBack() async throws {
        let (segments, windows) = try await rescued(Self.talk)
        #expect(windows == [20 * Self.rate])
        #expect(segments.map(\.text) == Self.heard.map(\.text) + [Self.skipped.text])
        #expect(segments.map(\.start) == [2, 7, 20])
    }

    /// A phone memo's room: handling noise loud enough to pass for a word, and a decode of it alone that writes "Grazie.".
    @Test("an opening over room tone or a room's handling noise, a short one, or an unsure decode add nothing to the window's line", arguments: [0, 1, 2, 3])
    func otherOpeningsStay(_ variant: Int) async throws {
        var segment = Self.skipped
        var samples = Self.talk
        var reply = Self.heard
        switch variant {
        case 0: samples = BlankFallbackFixture.roomTone.samples(seconds: 22.4)
        case 1: segment.tokens[0] = Self.timestamp(6)
        case 2: reply = reply.map { var unsure = $0; unsure.avgLogprob = -1.4; return unsure }
        default:
            samples = SyntheticRoom.room(seconds: 22.4)
            reply = [TranscriptionSegment(start: 0, end: 3, text: " Grazie.", avgLogprob: -0.28)]
        }
        let (segments, windows) = try await rescued(samples, segment: segment, reply: reply)
        #expect(segments.map(\.text) == [Self.skipped.text])
        #expect(segments.first?.start == ([0, 3].contains(variant) ? 20 : 0), "a room's opening starts where the model opened it")
        #expect(windows.count == (variant == 2 ? 1 : 0))
    }

    /// A memo where a voice 24 dB softer than the other one talks through the 20 s the model stepped over, and the decode of
    /// those 20 s opens on a "Grazie." over their first seconds.
    @Test("a voice softer than the recording's loudest still has the opening it was stepped over decoded, without a sign-off")
    func softerVoiceIsHeard() async throws {
        let loud = SyntheticRoom.mixed(SyntheticRoom.talk(seconds: 60, level: 0.3), SyntheticRoom.room(seconds: 60))
        let soft = SyntheticRoom.mixed(SyntheticRoom.talk(seconds: 22.4, level: 0.02), SyntheticRoom.room(seconds: 22.4, seed: 9))
        let samples = loud + soft
        var segment = Self.skipped
        segment.seek = loud.count
        segment.start += 60
        segment.end += 60
        let result = TranscriptionResult(text: "", segments: [segment], language: "en", timings: TranscriptionTimings())
        let options = WhisperKitTranscriber.decodingOptions(for: TranscriptionOptions(), pin: (language: "en", detectLanguage: false))
        let decoder = Decoder(reply: [TranscriptionSegment(start: 0, end: 2, text: " Grazie.", avgLogprob: -0.3)] + Self.heard)
        let segments = try await WhisperKitTranscriber.segments(
            of: [result], in: samples, options: options,
            energies: ProbeAudioExtractor.measure(samples: samples, sampleRate: Double(Self.rate)), timeTokenBegin: Self.timeTokenBegin
        ) { window, greedy in decoder.decode(window, greedy) }
        let windows = decoder.windows.withLock { $0 }
        #expect(windows == [20 * Self.rate])
        #expect(segments.map(\.start) == [62, 67, 80])
    }
}
