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

    @Test("the left channel is read only inside the speaker's own stretches, in at most six model calls")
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
            speaker: "Anna", in: conversation(), audioURL: url, channel: .left, entryID: "e1", source: .meetingSide
        )

        let voice = try #require(sample)
        let windows = recorder.windows
        let levels = windows.map(Self.rms)
        let annaSegments = conversation().segments.filter { $0.speaker == "Anna" }
        let outside = recorder.ranges.filter { range in
            !annaSegments.contains { $0.start <= range.lowerBound && range.upperBound <= $0.end }
                || (range.lowerBound < 45 && range.upperBound > 43)
        }
        let allLeft = levels.allSatisfy { (0.3...0.4).contains($0) }
        let squares = voice.embedding.reduce(0) { $0 + $1 * $1 }
        #expect(windows.count == 6)
        #expect(allLeft)
        #expect(outside.isEmpty)
        #expect(voice.seconds >= 8)
        #expect(voice.entryID == "e1")
        #expect(voice.source == .meetingSide)
        #expect(abs(squares - 1) < 0.001)
    }

    @Test("the right channel reads the other side")
    func readsRightChannel() async throws {
        let url = try makeStereoFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = Recorder()
        let sampler = SpeakerVoiceSampler(embed: Self.fakeEmbed(recorder))

        _ = await sampler.sample(
            speaker: "Anna", in: conversation(), audioURL: url, channel: .right, entryID: "e1", source: .meetingSide
        )

        let levels = recorder.windows.map(Self.rms)
        let allRight = levels.allSatisfy { (0.05...0.09).contains($0) }
        #expect(!levels.isEmpty)
        #expect(allRight)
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
