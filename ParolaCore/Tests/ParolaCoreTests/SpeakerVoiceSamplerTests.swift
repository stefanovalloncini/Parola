import AVFoundation
import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Speaker voice sampler")
struct SpeakerVoiceSamplerTests {
    private final class Recorder: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (windows: [[Float]](), ranges: [Range<Double>]()))

        var windows: [[Float]] { state.withLock { $0.windows } }
        var ranges: [Range<Double>] { state.withLock { $0.ranges } }

        func record(_ window: [Float]) { state.withLock { $0.windows.append(window) } }
        func record(_ range: Range<Double>) { state.withLock { $0.ranges.append(range) } }
    }

    private static func rms(_ samples: [Float]) -> Float {
        (samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1))).squareRoot()
    }

    private static func fakeEmbed(_ recorder: Recorder) -> SpeakerVoiceSampler.Embed {
        { window in
            recorder.record(window)
            var vector = [Float](repeating: 0, count: VoiceSample.dimension)
            vector[0] = 1
            vector[1] = rms(window)
            return vector
        }
    }

    /// Ninety seconds at 16 kHz: a loud 440 Hz tone on the left, a quiet 1 kHz tone on the right.
    private func makeStereoFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-voice-sampler-\(UUID().uuidString).wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(16_000 * 90)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let left = try #require(buffer.floatChannelData?[0])
        let right = try #require(buffer.floatChannelData?[1])
        for frame in 0..<Int(frames) {
            let t = Float(frame) / 16_000
            left[frame] = 0.5 * sin(2 * .pi * 440 * t)
            right[frame] = 0.1 * sin(2 * .pi * 1000 * t)
        }
        try file.write(from: buffer)
        return url
    }

    /// Anna talks for 8 s of every 10, Bruno for the other 2, and Bruno also cuts in at 43–45 s.
    private func conversation() -> Transcript {
        var segments: [TranscriptSegment] = []
        for block in 0..<9 {
            let start = Double(block * 10)
            segments.append(TranscriptSegment(id: segments.count, start: start, end: start + 8, text: "a", speaker: "Anna"))
            segments.append(TranscriptSegment(id: segments.count, start: start + 8, end: start + 10, text: "b", speaker: "Bruno"))
        }
        segments.append(TranscriptSegment(id: segments.count, start: 43, end: 45, text: "b", speaker: "Bruno"))
        return Transcript(segments: segments, language: "en", modelName: "test")
    }

    @Test("the left channel is read only inside the speaker's own stretches, in at most three model calls")
    func readsLeftChannelInsideOwnStretches() async throws {
        let url = try makeStereoFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = Recorder()
        let sampler = SpeakerVoiceSampler(
            embed: Self.fakeEmbed(recorder),
            open: { url, channel in
                let read = try await SpeakerVoiceSampler.openFile(url, channel: channel)
                return { range, stop in
                    recorder.record(range)
                    return try read(range, stop)
                }
            }
        )

        let sample = await sampler.sample(
            speaker: "Anna", in: conversation(), audioURL: url, channel: .left, entryID: "e1", source: .farSide
        )

        let voice = try #require(sample)
        let windows = recorder.windows
        let levels = windows.map(Self.rms)
        let annaSegments = conversation().segments.filter { $0.speaker == "Anna" }
        let outside = recorder.ranges.filter { range in
            !annaSegments.contains { $0.start <= range.lowerBound && range.upperBound <= $0.end }
                || (range.lowerBound < 45 && range.upperBound > 43)
        }
        let fullStretches = windows.allSatisfy { $0.count > 159_000 }
        let allLeft = levels.allSatisfy { (0.3...0.4).contains($0) }
        let squares = voice.embedding.reduce(0) { $0 + $1 * $1 }
        #expect(windows.count == 3)
        #expect(fullStretches)
        #expect(allLeft)
        #expect(outside.isEmpty)
        #expect(voice.seconds >= 8)
        #expect(voice.entryID == "e1")
        #expect(voice.source == .farSide)
        #expect(abs(squares - 1) < 0.001)
    }

    @Test("the right channel reads the other side")
    func readsRightChannel() async throws {
        let url = try makeStereoFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = Recorder()
        let sampler = SpeakerVoiceSampler(embed: Self.fakeEmbed(recorder))

        _ = await sampler.sample(
            speaker: "Anna", in: conversation(), audioURL: url, channel: .right, entryID: "e1", source: .farSide
        )

        let levels = recorder.windows.map(Self.rms)
        let allRight = levels.allSatisfy { (0.05...0.09).contains($0) }
        #expect(!levels.isEmpty)
        #expect(allRight)
    }

    static let stretchCases: [(Int, [Double])] = [
        (21, [7, 7, 7]), (9, [9]), (40, [10, 10, 10]), (25, [25.0 / 3, 25.0 / 3, 25.0 / 3]),
    ]

    private func countingSampler(_ recorder: Recorder) -> SpeakerVoiceSampler {
        SpeakerVoiceSampler(
            embed: Self.fakeEmbed(recorder),
            open: { _, _ in
                { range, _ in
                    recorder.record(range)
                    return [Float](repeating: 0.2, count: Int(((range.upperBound - range.lowerBound) * 16_000).rounded()))
                }
            }
        )
    }

    @Test("speech in one-second turns is cut into k = min(3, total / 10 s rounded up) equal stretches, 30 s at most",
          arguments: stretchCases)
    func stretchesFollowTheCalibration(_ turns: Int, _ expected: [Double]) async throws {
        let recorder = Recorder()
        var segments: [TranscriptSegment] = []
        for turn in 0..<turns {
            let start = Double(turn * 2)
            segments.append(TranscriptSegment(id: segments.count, start: start, end: start + 1, text: "a", speaker: "Anna"))
            segments.append(TranscriptSegment(id: segments.count, start: start + 1, end: start + 2, text: "b", speaker: "Bruno"))
        }

        let sample = await countingSampler(recorder).sample(
            speaker: "Anna", in: Transcript(segments: segments, language: "en", modelName: "test"),
            audioURL: URL(filePath: "/nonexistent.wav"), channel: .mixed, entryID: "e1", source: .file
        )

        let lengths = recorder.windows.map { Double($0.count) / 16_000 }
        let close = lengths.count == expected.count && zip(lengths, expected).allSatisfy { abs($0 - $1) < 0.01 }
        let overlapsBruno = recorder.ranges.filter { Int($0.lowerBound) % 2 == 1 || $0.upperBound - $0.lowerBound > 1.0001 }
        #expect(close, "\(lengths)")
        #expect(overlapsBruno.isEmpty)
        #expect(abs((sample?.seconds ?? 0) - expected.reduce(0, +)) < 0.01)
    }

    @Test("a speaker's own overlapping segments count once and an unlabelled segment over them is left out")
    func ownOverlapsCountOnce() async throws {
        let recorder = Recorder()
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 5, text: "a", speaker: "Anna"),
                TranscriptSegment(id: 1, start: 1, end: 5, text: "a", speaker: "Anna"),
                TranscriptSegment(id: 2, start: 3, end: 4, text: "?"),
                TranscriptSegment(id: 3, start: 10, end: 16, text: "a", speaker: "Anna"),
            ],
            language: "en", modelName: "test"
        )

        let sample = await countingSampler(recorder).sample(
            speaker: "Anna", in: transcript, audioURL: URL(filePath: "/nonexistent.wav"), channel: .mixed,
            entryID: "e1", source: .file
        )

        let overUnlabelled = recorder.ranges.filter { $0.overlaps(3.0..<4.0) }
        #expect(recorder.windows.count == 1)
        #expect(overUnlabelled.isEmpty)
        #expect(abs((sample?.seconds ?? 0) - 10) < 0.01)
    }

    @Test("with the model not on disk the sampler gives nothing and never reaches the model")
    func noModelNoSample() async throws {
        let recorder = Recorder()
        let sampler = SpeakerVoiceSampler(
            embed: Self.fakeEmbed(recorder),
            open: { _, _ in { _, _ in [Float](repeating: 0.2, count: 160_000) } },
            modelReady: { false }
        )
        let sample = await sampler.sample(
            speaker: "Anna", in: conversation(), audioURL: URL(filePath: "/nonexistent.wav"), channel: .mixed,
            entryID: "e1", source: .file
        )
        #expect(sample == nil)
        #expect(recorder.windows.isEmpty)
    }

    @Test("a batch keeps the model loaded and lets it go even when the batch throws")
    func batchEndsOnThrow() async throws {
        let takes = OSAllocatedUnfairLock(initialState: [String]())
        let sampler = SpeakerVoiceSampler(
            embed: { _ in [] },
            begin: { takes.withLock { $0.append("begin") } },
            end: { takes.withLock { $0.append("end") } }
        )
        struct Stop: Error {}
        await #expect(throws: Stop.self) {
            try await sampler.withBatch { throw Stop() }
        }
        let seen = takes.withLock { $0 }
        #expect(seen == ["begin", "end"])
    }

    @Test("a speaker with less than the minimum speech gives nothing and never reaches the model")
    func underMinimumSpeech() async throws {
        let recorder = Recorder()
        let sampler = SpeakerVoiceSampler(
            embed: Self.fakeEmbed(recorder),
            open: { _, _ in { _, _ in [Float](repeating: 0.2, count: 160_000) } }
        )
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 4, text: "a", speaker: "Anna"),
                TranscriptSegment(id: 1, start: 4, end: 30, text: "b", speaker: "Bruno"),
                TranscriptSegment(id: 2, start: 30, end: 33, text: "a", speaker: "Anna"),
            ],
            language: "en", modelName: "test"
        )

        let sample = await sampler.sample(
            speaker: "Anna", in: transcript, audioURL: URL(filePath: "/nonexistent.wav"), channel: .mixed,
            entryID: "e1", source: .file
        )

        #expect(sample == nil)
        #expect(recorder.windows.isEmpty)
    }

    @Test("a read that never returns is abandoned at the deadline")
    func parkedReadIsAbandoned() async throws {
        let clock = TestClock()
        let unblock = DispatchSemaphore(value: 0)
        defer { unblock.signal() }
        let recorder = Recorder()
        let sampler = SpeakerVoiceSampler(
            embed: Self.fakeEmbed(recorder),
            open: { _, _ in
                { _, _ in
                    unblock.wait()
                    return []
                }
            },
            clock: clock
        )
        let transcript = conversation()
        let run = Task {
            await sampler.sample(
                speaker: "Anna", in: transcript, audioURL: URL(filePath: "/nonexistent.wav"), channel: .mixed,
                entryID: "e1", source: .file
            )
        }

        await clock.waitForSleeper()
        clock.advance(by: FileReadDeadline.header)

        let sample = await run.value
        #expect(sample == nil)
        #expect(recorder.windows.isEmpty)
    }

    @Test("a cancel stops the sampler before the next stretch")
    func cancelStopsBeforeNextStretch() async throws {
        let recorder = Recorder()
        let started = UninterruptibleGate()
        let proceed = UninterruptibleGate()
        defer { proceed.open() }
        let sampler = SpeakerVoiceSampler(
            embed: { window in
                recorder.record(window)
                started.open()
                await proceed.wait()
                return [Float](repeating: 0.1, count: VoiceSample.dimension)
            },
            open: { _, _ in { _, _ in [Float](repeating: 0.2, count: 160_000) } }
        )
        let transcript = conversation()
        let run = Task {
            await sampler.sample(
                speaker: "Anna", in: transcript, audioURL: URL(filePath: "/nonexistent.wav"), channel: .mixed,
                entryID: "e1", source: .file
            )
        }

        await started.wait()
        run.cancel()
        proceed.open()

        let sample = await run.value
        #expect(sample == nil)
        #expect(recorder.windows.count == 1)
    }
}
