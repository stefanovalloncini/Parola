import Foundation
import Testing
import os
@preconcurrency import FluidAudio
@testable import ParolaCore

private let frameSeconds = ParakeetWindows.frameSeconds

/// Frame levels from (seconds, dBFS) stretches.
private func levels(_ stretches: [(Double, Float)]) -> [Float] {
    stretches.flatMap { [Float](repeating: $0.1, count: Int(($0.0 / frameSeconds).rounded())) }
}

private func seconds(_ sample: Int) -> Double { Double(sample) / Double(ParakeetWindows.sampleRate) }

private func token(_ text: String, _ start: Double, _ end: Double) -> TokenTiming {
    TokenTiming(token: text, tokenId: 0, startTime: start, endTime: end, confidence: 0.9)
}

@Suite("Parakeet windows")
struct ParakeetWindowsTests {
    @Test("windows open in the pause before speech, skip long pauses and leave no speech frame out")
    func windowsFollowThePauses() {
        let speech: Float = -20, pause: Float = -120
        let audio = levels([(0.6, pause), (9, speech), (2, pause), (6, speech), (0.5, pause), (5, speech), (3, pause)])
        let sampleCount = audio.count * ParakeetWindows.frameSamples

        let windows = ParakeetWindows.plan(levels: audio, sampleCount: sampleCount)

        #expect(windows.count == 2)
        #expect(abs(seconds(windows[0].start) - 0.4) < 0.01)
        #expect(abs(seconds(windows[1].start) - 11.4) < 0.01)
        #expect(seconds(windows[1].end) > 23.1)
        for window in windows { #expect(seconds(window.end - window.start) <= 14.5) }
        for (frame, level) in audio.enumerated() where level == speech {
            let sample = frame * ParakeetWindows.frameSamples
            #expect(windows.contains { $0.start <= sample && sample < $0.end }, "speech at \(seconds(sample)) s is in no window")
        }
    }

    @Test("a click or a knock gets no window of its own, a short word and a run of faint syllables do")
    func soundTooShortForAWordIsNotDecoded() {
        let loud: Float = -20, pause: Float = -70
        let bursts = (0..<8).flatMap { _ in [(0.08, loud), (0.1, pause)] }
        let audio = levels([(3, pause), (0.06, loud), (3, pause), (0.2, loud), (3, pause)] + bursts + [(3, pause), (6, loud), (3, pause)])
        let sampleCount = audio.count * ParakeetWindows.frameSamples

        let windows = ParakeetWindows.plan(levels: audio, sampleCount: sampleCount)

        #expect(windows.count == 3)
        #expect(!windows.contains { $0.start <= Int(3.03 * 16_000) && Int(3.03 * 16_000) < $0.end }, "the click at 3 s got a window")
        #expect(windows.contains { $0.start <= Int(6.15 * 16_000) && Int(6.15 * 16_000) < $0.end }, "the word at 6 s got no window")
    }

    @Test("a window that decodes to nothing but an unsure stock reply over a knock is dropped; over a voice, or sure, it stays")
    func strayReplyOverAKnockIsDropped() async throws {
        let audio = levels([(3, -70), (0.4, -20), (3, -70)])
        let sampleCount = audio.count * ParakeetWindows.frameSamples
        let quiet = [Float](repeating: 0, count: 3 * ParakeetWindows.sampleRate)
        let knock = quiet + SyntheticRoom.room(seconds: 0.4, level: 0.05, rustleEvery: nil) + quiet
        let voice = quiet + SyntheticRoom.talk(seconds: 0.4) + quiet
        func decoded(_ signal: [Float], _ text: String, confidence: Float) async throws -> [String] {
            try await ParakeetWindows.decode(
                sampleCount: sampleCount, levels: audio, workers: 1,
                read: { start, count in Array(signal[start..<min(signal.count, start + count)]) },
                decode: { _, _ in [TokenTiming(token: text, tokenId: 0, startTime: 0.25, endTime: 0.5, confidence: confidence)] }
            ).map(\.token)
        }

        let knocked = try await decoded(knock, " Yeah.", confidence: 0.6)
        let hummed = try await decoded(knock, " Mm-hmm.", confidence: 0.5)
        let voiced = try await decoded(voice, " Yeah.", confidence: 0.6)
        let sure = try await decoded(knock, " Okay.", confidence: 0.9)
        let word = try await decoded(knock, " Sì.", confidence: 0.6)
        #expect(knocked.isEmpty)
        #expect(hummed.isEmpty)
        #expect(voiced == [" Yeah."])
        #expect(sure == [" Okay."])
        #expect(word == [" Sì."])
    }

    @Test("speech with no pause longer than a window is cut at its quietest point")
    func longSpeechIsCutAtAValley() {
        let audio = levels([(0.5, -120), (10, -20), (0.1, -45), (12, -20), (1, -120)])

        let windows = ParakeetWindows.plan(levels: audio, sampleCount: audio.count * ParakeetWindows.frameSamples)

        #expect(windows.count == 2)
        #expect(abs(seconds(windows[0].end) - 10.5) < 0.05)
        #expect(windows[1].start == windows[0].end)
        for window in windows { #expect(seconds(window.end - window.start) <= 14.5) }
    }

    @Test("steady noise has no pauses to cut on, so every second of it is decoded")
    func steadyNoiseIsDecodedWhole() {
        let audio = levels([(40, -30)])
        let sampleCount = audio.count * ParakeetWindows.frameSamples

        let windows = ParakeetWindows.plan(levels: audio, sampleCount: sampleCount)

        #expect(windows.first?.start == 0)
        #expect(windows.last?.end == sampleCount)
        #expect(zip(windows, windows.dropFirst()).allSatisfy { $0.end == $1.start })
    }

    @Test("a window that decodes blank is decoded again from an earlier start, and no word comes back twice")
    func blankWindowIsRetriedWithoutDuplicates() async throws {
        let audio = levels([(0.5, -120), (6, -20), (2, -120), (6, -20), (1, -120)])
        let sampleCount = audio.count * ParakeetWindows.frameSamples
        let windows = ParakeetWindows.plan(levels: audio, sampleCount: sampleCount)
        try #require(windows.count == 2)
        let second = windows[1].start
        let calls = OSAllocatedUnfairLock<[Int]>(initialState: [])

        let tokens = try await ParakeetWindows.decode(
            sampleCount: sampleCount,
            levels: audio,
            workers: 2,
            read: { start, count in [Float](repeating: Float(start), count: count) },
            decode: { _, samples in
                let start = Int(samples[0])
                calls.withLock { $0.append(start) }
                if start == 0 || start == windows[0].start {
                    return (0..<12).map { token(" one", 0.2 + Double($0) * 0.4, 0.5 + Double($0) * 0.4) }
                }
                guard start < second else { return [] }
                let lead = seconds(second - start)
                return [token(" tail", lead - 0.2, lead - 0.05)]
                    + (0..<12).map { token(" two", lead + 0.2 + Double($0) * 0.4, lead + 0.5 + Double($0) * 0.4) }
            }
        )

        #expect(tokens.filter { $0.token == " one" }.count == 12)
        #expect(tokens.filter { $0.token == " two" }.count == 12)
        #expect(!tokens.contains { $0.token == " tail" })
        #expect(zip(tokens, tokens.dropFirst()).allSatisfy { $0.startTime <= $1.startTime })
        #expect(calls.withLock { $0 }.count == 3)
    }

    @Test("a blank window that opens on the first sample, as a live decode does, is decoded again from later starts")
    func blankWindowAtTheStartMovesLater() async throws {
        let audio = levels([(6, -20), (1, -120)])
        let sampleCount = audio.count * ParakeetWindows.frameSamples
        let calls = OSAllocatedUnfairLock<[Int]>(initialState: [])

        let tokens = try await ParakeetWindows.decode(
            sampleCount: sampleCount,
            levels: audio,
            workers: 1,
            read: { start, count in [Float](repeating: Float(start), count: count) },
            decode: { _, samples in
                let start = Int(samples[0])
                calls.withLock { $0.append(start) }
                guard seconds(start) >= 0.48 else { return [] }
                return (0..<12).map { token(" word", Double($0) * 0.4, Double($0) * 0.4 + 0.3) }
            }
        )

        #expect(calls.withLock { $0 }.map(seconds) == [0, 0.24, 0.48])
        #expect(tokens.count == 12)
    }

    /// The rig's first Parakeet dictation: talking right after the press, the first live decode held 0.7 s with the
    /// word's first 80 ms at its end, the plan came back empty, and the decode indexed a window that wasn't there.
    @Test("a decode too short to hold a window decodes nothing instead of crashing")
    func noWindowDecodesNothing() async throws {
        let audio = levels([(0.62, -120), (0.08, -20)])
        let sampleCount = audio.count * ParakeetWindows.frameSamples
        #expect(ParakeetWindows.plan(levels: audio, sampleCount: sampleCount).isEmpty)
        let calls = OSAllocatedUnfairLock(initialState: 0)

        let tokens = try await ParakeetWindows.decode(
            sampleCount: sampleCount,
            levels: audio,
            workers: 1,
            read: { _, count in [Float](repeating: 0, count: count) },
            decode: { _, _ in
                calls.withLock { $0 += 1 }
                return []
            }
        )

        #expect(tokens.isEmpty)
        #expect(calls.withLock { $0 } == 0)
    }
}

@Suite("Parakeet batch segments")
struct ParakeetBatchSegmentTests {
    @Test("a segment that reaches the token limit ends before a word, not inside one")
    func tokenLimitCutsBetweenWords() {
        var timings: [TokenTiming] = []
        for index in 0..<ParakeetTranscriber.maxTokensPerSegment - 1 {
            timings.append(token(" w", Double(index) * 0.1, Double(index) * 0.1 + 0.05))
        }
        let base = Double(timings.count) * 0.1
        timings += [token(" me", base, base + 0.05), token("ter", base + 0.1, base + 0.15), token(" next", base + 0.2, base + 0.25)]
        let result = ASRResult(
            text: timings.map(\.token).joined(), confidence: 0.9, duration: base + 1, processingTime: 0, tokenTimings: timings
        )

        let segments = ParakeetTranscriber.makeSegments(from: result, includeWords: false)

        #expect(segments.count == 2)
        #expect(segments[0].text.hasSuffix(" meter"))
        #expect(segments[1].text == "next")
    }
}
