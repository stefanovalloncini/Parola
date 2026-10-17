import AVFoundation
import Foundation
import Testing
import os
@testable import ParolaCore

private let benchEnvironment = ProcessInfo.processInfo.environment

/// Release-to-text on Parakeet: the streaming tail decode against recording a file and transcribing it after the release.
/// Runs only with PAROLA_B5_BENCH=1, PAROLA_B5_STORE (a models folder), PAROLA_B5_WAV (16 kHz speech) and PAROLA_B5_OUT.
@Suite("Dictation release latency bench", .serialized, .enabled(if: benchEnvironment["PAROLA_B5_BENCH"] != nil))
struct DictationLatencyBench {
    private static let sampleRate = 16_000
    private static let seconds = benchEnvironment["PAROLA_B5_SECONDS"].map { $0.split(separator: ",").compactMap { Int($0) } } ?? [5, 20, 60]
    private static let runs = benchEnvironment["PAROLA_B5_RUNS"].flatMap { Int($0) } ?? 3

    private static func samples(of url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength)))
    }

    private static func writeWav(_ samples: [Float], to url: URL) throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData?[0].update(from: $0.baseAddress!, count: samples.count) }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        ])
        try file.write(from: buffer)
    }

    private final class Feed: Sendable {
        private let handler = OSAllocatedUnfairLock<(@Sendable ([Float]) -> Void)?>(initialState: nil)
        func install(_ new: @escaping @Sendable ([Float]) -> Void) { handler.withLock { $0 = new } }
        func push(_ chunk: [Float]) { handler.withLock { $0 }?(chunk) }
    }

    private func streamingRun(model: String, speech: [Float], store: ModelStore, cache: StreamingModelCache) async throws -> (ms: Double, text: String) {
        let feed = Feed()
        let capture = CaptionCapture(
            requestPermission: { true }, deniedText: "", start: { feed.install($0) }, stop: {}, interruptStart: nil
        )
        let session = StreamingTranscriptionSession(
            modelStore: store, purpose: .dictation, modelCache: cache, capture: { _ in capture }
        )
        let events = try await session.start(options: TranscriptionOptions(model: model, language: "en"))
        let confirmed = OSAllocatedUnfairLock<[String]>(initialState: [])
        let partial = OSAllocatedUnfairLock<String>(initialState: "")
        let consumer = Task {
            for await event in events {
                switch event {
                case .confirmed(let segment): confirmed.withLock { $0.append(segment.text) }; partial.withLock { $0 = "" }
                case .partial(let text): partial.withLock { $0 = text }
                default: break
                }
            }
        }
        let chunk = Self.sampleRate / 10
        let startedAt = ContinuousClock.now
        var index = 0
        while index * chunk < speech.count {
            let end = min(speech.count, (index + 1) * chunk)
            feed.push(Array(speech[(index * chunk)..<end]))
            index += 1
            try await Task.sleep(until: startedAt + .milliseconds(index * 100), clock: .continuous)
        }
        let released = ContinuousClock.now
        await session.stopCapturing()
        await session.stop()
        await consumer.value
        let elapsed = released.duration(to: .now)
        return (Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15, confirmed.withLock { $0 }.joined(separator: " "))
    }

    private func fallbackRun(model: String, speech: [Float], store: ModelStore, session: TranscriptionSession) async throws -> (ms: Double, text: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("b5-bench-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.writeWav(speech, to: url)
        let released = ContinuousClock.now
        let transcript = try await session.transcribe(
            source: FileAudioSource(url: url), options: TranscriptionOptions(model: model, language: "en")
        )
        let elapsed = released.duration(to: .now)
        return (Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15, transcript.text)
    }

    private func summary(_ values: [Double]) -> String {
        let sorted = values.sorted()
        return String(format: "median %.0f ms (min %.0f, max %.0f)", sorted[sorted.count / 2], sorted.first ?? 0, sorted.last ?? 0)
    }

    @Test("measure", .timeLimit(.minutes(30)))
    func measure() async throws {
        let storeURL = URL(fileURLWithPath: try #require(benchEnvironment["PAROLA_B5_STORE"]))
        let speech = try Self.samples(of: URL(fileURLWithPath: try #require(benchEnvironment["PAROLA_B5_WAV"])))
        let outURL = URL(fileURLWithPath: try #require(benchEnvironment["PAROLA_B5_OUT"]))
        let store = ModelStore(modelsDirectory: storeURL)
        var lines: [String] = []
        for model in (benchEnvironment["PAROLA_B5_MODELS"] ?? "nvidia_parakeet-tdt-0.6b-v3").split(separator: ",").map(String.init) {
            if !store.isInstalled(model) {
                await ParolaCoreBootstrap.registerBuiltInEngines()
                _ = try await store.download(variant: model, progress: nil)
            }
            let cache = StreamingModelCache()
            await cache.warm(model, store: store)
            let fallback = TranscriptionSession(modelStore: store, observesMemoryPressure: false)
            await fallback.prewarm(modelName: model)
            _ = try await fallbackRun(model: model, speech: Array(speech.prefix(Self.sampleRate * 3)), store: store, session: fallback)
            for seconds in Self.seconds {
                let clip = Array(speech.prefix(seconds * Self.sampleRate))
                var streaming: [Double] = []
                var afterRelease: [Double] = []
                var streamingText = ""
                var fallbackText = ""
                for _ in 0..<Self.runs {
                    let s = try await streamingRun(model: model, speech: clip, store: store, cache: cache)
                    streaming.append(s.ms)
                    streamingText = s.text
                    let f = try await fallbackRun(model: model, speech: clip, store: store, session: fallback)
                    afterRelease.append(f.ms)
                    fallbackText = f.text
                }
                lines.append("\(model) \(seconds)s streaming tail: \(summary(streaming)); file after release: \(summary(afterRelease))")
                lines.append("  streaming text: \(streamingText.prefix(90))")
                lines.append("  file text:      \(fallbackText.prefix(90))")
                try lines.joined(separator: "\n").write(to: outURL, atomically: true, encoding: .utf8)
            }
        }
    }
}
