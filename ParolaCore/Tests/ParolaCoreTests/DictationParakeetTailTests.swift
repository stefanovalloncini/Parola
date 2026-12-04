import Foundation
import Testing
import os
@preconcurrency import FluidAudio
@testable import ParolaCore

@Suite("Dictation tail decode on Parakeet")
struct DictationParakeetTailTests {
    private static let sampleRate = 16_000

    private static func token(_ text: String, _ start: Double, _ end: Double) -> TokenTiming {
        TokenTiming(token: text, tokenId: 0, startTime: start, endTime: end, confidence: 0.9)
    }

    private static func asr(_ timings: [TokenTiming]) -> ASRResult {
        ASRResult(text: timings.map(\.token).joined(), confidence: 0.9, duration: 0, processingTime: 0, tokenTimings: timings)
    }

    private final class Mic: Sendable {
        private let callback = OSAllocatedUnfairLock<(@Sendable ([Float]) -> Bool)?>(initialState: nil)
        func install(_ new: @escaping @Sendable ([Float]) -> Bool) { callback.withLock { $0 = new } }
        var installed: Bool { callback.withLock { $0 != nil } }
        func pushNumberedSeconds(_ count: Int) {
            let handler = callback.withLock { $0 }
            let chunk = (0..<count).flatMap { second in
                [Float](repeating: Float(second + 1) / 100, count: DictationParakeetTailTests.sampleRate)
            }
            _ = handler?(chunk)
        }

        func push(seconds: Double) {
            let handler = callback.withLock { $0 }
            _ = handler?([Float](repeating: 0.1, count: Int(seconds * Double(DictationParakeetTailTests.sampleRate))))
        }
    }

    private static func eventually(_ condition: @escaping @Sendable () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(120)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return condition()
    }

    @Test("release decodes the unconfirmed window in one pass, not the whole take")
    func releaseDecodesOnlyTheUnconfirmedWindow() async throws {
        let decodedSeconds = OSAllocatedUnfairLock<[Double]>(initialState: [])
        let confirmed = OSAllocatedUnfairLock<[String]>(initialState: [])
        let results = OSAllocatedUnfairLock<[ASRResult]>(initialState: [
            Self.asr([
                Self.token(" one", 4.0, 4.8), Self.token(".", 4.8, 4.85),
                Self.token(" two", 5.5, 6.0), Self.token(".", 6.0, 6.05),
            ]),
            Self.asr([Self.token(" two", 2.5, 3.0), Self.token(".", 3.0, 3.05), Self.token(" three", 3.5, 4.0)]),
        ])
        let options = TranscriptionOptions(model: "nvidia_parakeet-tdt-0.6b-v3", language: "en")
        let decoder = ParakeetStreamingDecoder.decoder(options: options) { samples in
            decodedSeconds.withLock { $0.append(Double(samples.count) / Double(Self.sampleRate)) }
            return results.withLock { $0.isEmpty ? Self.asr([]) : $0.removeFirst() }
        }
        var configuration = StreamingTranscriptionSession.loopConfiguration(
            engine: .parakeet, wantsConfirmedAudio: false, waitsForModelOnStop: false
        )
        configuration.useVAD = false
        let mic = Mic()
        let loop = StreamingRealtimeLoop(
            configuration: configuration,
            decodingOptions: decoder.options,
            dependencies: .init(
                requestPermission: { true },
                startCapture: { mic.install($0) },
                stopCapture: {},
                transcribe: decoder.transcribe,
                tick: { try await Task.sleep(nanoseconds: 200_000) }
            ),
            onPartial: { _ in },
            onEnergy: { _ in },
            onConfirmed: { batch in confirmed.withLock { $0.append(contentsOf: batch.segments.map(\.text)) } }
        )
        let run = Task { await loop.run() }
        #expect(await Self.eventually { mic.installed })

        mic.push(seconds: 12)
        #expect(await Self.eventually { decodedSeconds.withLock { $0.count } == 1 })
        #expect(await Self.eventually { confirmed.withLock { $0.count } == 1 })
        mic.push(seconds: 1)
        await loop.stop()
        _ = await run.value

        let decodes = decodedSeconds.withLock { $0 }
        #expect(decodes.count == 2, "release adds exactly one decode: \(decodes)")
        let tail = try #require(decodes.last)
        #expect(tail < 13 - 3, "the tail pass reads from just before the confirmed boundary, not the whole take: \(tail)")
        #expect(tail <= 15)
        #expect(confirmed.withLock { $0 }.first == "one.")
        #expect(confirmed.withLock { $0 }.last?.contains("three") == true, "the unconfirmed words are final at release")
    }

    @Test("a release with no new audio since the last decode adds no pass")
    func releaseWithNothingNewDecodesNothing() async throws {
        let decodes = OSAllocatedUnfairLock(initialState: 0)
        let confirmed = OSAllocatedUnfairLock<[String]>(initialState: [])
        let decoder = ParakeetStreamingDecoder.decoder(
            options: TranscriptionOptions(model: "nvidia_parakeet-tdt-0.6b-v3", language: "en")
        ) { _ in
            decodes.withLock { $0 += 1 }
            return Self.asr([Self.token(" hello", 1.0, 1.5), Self.token(".", 1.5, 1.55)])
        }
        var configuration = StreamingTranscriptionSession.loopConfiguration(
            engine: .parakeet, wantsConfirmedAudio: false, waitsForModelOnStop: false
        )
        configuration.useVAD = false
        let mic = Mic()
        let loop = StreamingRealtimeLoop(
            configuration: configuration,
            decodingOptions: decoder.options,
            dependencies: .init(
                requestPermission: { true },
                startCapture: { mic.install($0) },
                stopCapture: {},
                transcribe: decoder.transcribe,
                tick: { try await Task.sleep(nanoseconds: 200_000) }
            ),
            onPartial: { _ in },
            onEnergy: { _ in },
            onConfirmed: { batch in confirmed.withLock { $0.append(contentsOf: batch.segments.map(\.text)) } }
        )
        let run = Task { await loop.run() }
        #expect(await Self.eventually { mic.installed })
        mic.push(seconds: 3)
        #expect(await Self.eventually { decodes.withLock { $0 } == 1 })
        await loop.stop()
        _ = await run.value

        #expect(decodes.withLock { $0 } == 1)
        #expect(confirmed.withLock { $0 } == ["hello."], "the held words are promoted without another decode")
    }

    @Test("20 s of speech waiting for the first decode keep their start for dictation, and captions may drop it")
    func backlogKeepsTheStartOfADictation() async throws {
        for (purpose, keepsStart) in [(StreamingPurpose.dictation, true), (.captions, false)] {
            let confirmed = OSAllocatedUnfairLock<[String]>(initialState: [])
            let decodes = OSAllocatedUnfairLock(initialState: 0)
            let decoder = ParakeetStreamingDecoder.decoder(
                options: TranscriptionOptions(model: "nvidia_parakeet-tdt-0.6b-v3", language: "en"),
                clampsToModelWindow: purpose != .dictation
            ) { samples in
                decodes.withLock { $0 += 1 }
                let seconds = samples.count / Self.sampleRate
                return Self.asr((0..<seconds).map { index in
                    let second = Int((samples[index * Self.sampleRate] * 100).rounded()) - 1
                    return Self.token(" w\(second)", Double(index), Double(index) + 0.5)
                })
            }
            var configuration = StreamingTranscriptionSession.loopConfiguration(
                engine: .parakeet, wantsConfirmedAudio: false, waitsForModelOnStop: false, purpose: purpose
            )
            configuration.useVAD = false
            let mic = Mic()
            let loop = StreamingRealtimeLoop(
                configuration: configuration,
                decodingOptions: decoder.options,
                dependencies: .init(
                    requestPermission: { true },
                    startCapture: { mic.install($0) },
                    stopCapture: {},
                    transcribe: decoder.transcribe,
                    tick: { try await Task.sleep(nanoseconds: 200_000) }
                ),
                onPartial: { _ in },
                onEnergy: { _ in },
                onConfirmed: { batch in confirmed.withLock { $0.append(contentsOf: batch.segments.map(\.text)) } }
            )
            let run = Task { await loop.run() }
            #expect(await Self.eventually { mic.installed })
            mic.pushNumberedSeconds(20)
            #expect(await Self.eventually { decodes.withLock { $0 } >= 1 })
            await loop.stop()
            _ = await run.value

            let words = confirmed.withLock { $0 }.joined(separator: " ")
            #expect(words.contains("w0") == keepsStart, "\(purpose): \(words)")
            #expect(words.contains("w19"), "\(purpose): the end is always there")
        }
    }
}
