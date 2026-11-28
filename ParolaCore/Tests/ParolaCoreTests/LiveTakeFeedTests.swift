import AVFoundation
import Foundation
import Testing
import os
@preconcurrency import WhisperKit
@testable import ParolaCore

private final class ParkedDecodes: Sendable {
    private let counts = OSAllocatedUnfairLock<[Int]>(initialState: [])
    let started = Awaitable(0)

    var decodedSampleCounts: [Int] { counts.withLock { $0 } }

    func decoder(_ lease: StreamingModelLease, _ options: TranscriptionOptions) -> StreamingRealtimeLoop.Decoder {
        .init(options: DecodingOptions()) { [self] samples, _, _ in
            counts.withLock { $0.append(samples.count) }
            started.increment()
            try await Task.sleep(for: .seconds(3600))
            return TranscriptionResult(text: "", segments: [], language: "en", timings: TranscriptionTimings())
        }
    }
}

private func buffer(of samples: ArraySlice<Float>) throws -> AVAudioPCMBuffer {
    let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
    let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
    pcm.frameLength = AVAudioFrameCount(samples.count)
    let channel = try #require(pcm.floatChannelData?[0])
    for (index, sample) in samples.enumerated() { channel[index] = sample }
    return pcm
}

@Suite("Live take feed")
struct LiveTakeFeedTests {
    private static let tiny = "openai_whisper-tiny"

    @Test("a live session whose decode never returns holds up neither the file writer nor the take")
    func parkedDecodeNeverBlocksTheWriter() async throws {
        let store = ModelStore(modelsDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-live-feed-\(UUID().uuidString)"))
        try store.seedInstalledModel(Self.tiny)
        let feed = LiveTakeFeed()
        let decodes = ParkedDecodes()
        let session = StreamingTranscriptionSession(
            modelStore: store, purpose: .captions, modelCache: StreamingModelCache.probing(CacheProbe()),
            capture: { _ in .fed(by: feed) }, makeDecoder: decodes.decoder
        )
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        let events = try #require(try await starting.value("the live session to start"))

        let written = Awaitable(0)
        let writer = CaptureFileWriter { _ in written.increment() }
        writer.setTee(feed.mac)
        let samples = [Float](repeating: 0, count: 1_600) + [Float](repeating: 0.5, count: 32_400)
        let chunks = stride(from: 0, to: samples.count, by: 1_000).map { samples[$0..<min($0 + 1_000, samples.count)] }
        let writing = GuardedTask {
            for chunk in chunks { writer.write(try buffer(of: chunk)) }
        }
        _ = try await writing.value("every write call to return")

        let writes = written.value
        #expect(writes == chunks.count)
        await decodes.started.wait(atLeast: 1, "the session to start decoding the take's audio")
        let firstDecode = decodes.decodedSampleCounts.first ?? 0
        #expect(firstDecode >= 16_000)
        let held = feed.monoAudio(from: 0, to: 10)?.samples.count
        #expect(held == samples.count)

        let cancelling = GuardedTask { await session.cancel() }
        _ = try await cancelling.value("the cancel to end the parked decode")
        var finished = false
        for await event in events {
            if case .finished = event { finished = true }
        }
        #expect(!finished)
    }

    @Test("the tee sees only chunks the file took")
    func teeFollowsTheFile() throws {
        let heard = OSAllocatedUnfairLock<[Int]>(initialState: [])
        let failing = OSAllocatedUnfairLock(initialState: false)
        let writer = CaptureFileWriter { _ in
            if failing.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
        }
        writer.setTee { chunk in heard.withLock { $0.append(chunk.count) } }
        let chunk = try buffer(of: [Float](repeating: 0.1, count: 400)[...])

        writer.write(chunk)
        writer.setPaused(true)
        writer.write(chunk)
        writer.setPaused(false)
        failing.withLock { $0 = true }
        writer.write(chunk)
        failing.withLock { $0 = false }
        writer.write(chunk)

        let counts = heard.withLock { $0 }
        #expect(counts == [400])
    }
}
