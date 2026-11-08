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

    private func rescued(
        _ fixture: BlankFallbackFixture, segment: TranscriptionSegment = skipped, reply: [TranscriptionSegment] = heard
    ) async throws -> (segments: [TranscriptionSegment], windows: [Int]) {
        let samples = fixture.samples(seconds: 22.4)
        let options = WhisperKitTranscriber.decodingOptions(for: TranscriptionOptions(), pin: (language: "en", detectLanguage: false))
        let decoder = Decoder(reply: reply)
        let out = try await SkippedOpeningRescue.rescued(
            [segment], in: samples, options: options, speechFloor: nil, timeTokenBegin: Self.timeTokenBegin
        ) { window, greedy in decoder.decode(window, greedy) }
        return (out, decoder.windows.withLock { $0 })
    }

    @Test("a window that opened 20 s in over voice gets the 20 s decoded, and its line starts where it was spoken")
    func theSkippedSentenceComesBack() async throws {
        let (segments, windows) = try await rescued(.speech)
        #expect(windows == [20 * Self.rate])
        #expect(segments.map(\.text) == Self.heard.map(\.text) + [Self.skipped.text])
        #expect(segments.map(\.start) == [2, 7, 20])
    }

    @Test("an opening over room tone, a short one, or an unsure decode leave the window alone", arguments: [0, 1, 2])
    func otherOpeningsStay(_ variant: Int) async throws {
        var segment = Self.skipped
        var fixture = BlankFallbackFixture.speech
        var reply = Self.heard
        switch variant {
        case 0: fixture = .roomTone
        case 1: segment.tokens[0] = Self.timestamp(6)
        default: reply = reply.map { var unsure = $0; unsure.avgLogprob = -1.4; return unsure }
        }
        let (segments, windows) = try await rescued(fixture, segment: segment, reply: reply)
        #expect(segments.map(\.text) == [Self.skipped.text])
        #expect(segments.first?.start == 0)
        #expect(windows.count == (variant == 2 ? 1 : 0))
    }
}
