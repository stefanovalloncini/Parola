import CoreML
import Foundation
import Testing
@preconcurrency import FluidAudio
@preconcurrency import WhisperKit
@testable import ParolaCore

private func unloadedParakeet() -> AsrModels {
    AsrModels(
        encoder: nil, preprocessor: MLModel(), decoder: MLModel(), joint: MLModel(),
        configuration: MLModelConfiguration(), vocabulary: [:], version: .v2
    )
}

@Suite("Where live models run")
struct LiveComputeUnitsTests {
    private static let tiny = "openai_whisper-tiny"
    private static let parakeet = "nvidia_parakeet-tdt-0.6b-v2"

    private static func makeStore() -> ModelStore {
        ModelStore(modelsDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("live-compute-tests-\(UUID().uuidString)"))
    }

    private static func cache(
        loads: Awaitable<[LiveComputeUnits]>, parakeetLoads: Awaitable<[LiveComputeUnits]> = Awaitable([])
    ) -> StreamingModelCache {
        StreamingModelCache(
            loader: { _, _, units in
                loads.update { $0.append(units) }
                return try await StreamingModelCache.makeUnloadedKit()
            },
            parakeetLoader: { _, _, units in
                parakeetLoads.update { $0.append(units) }
                return unloadedParakeet()
            },
            reloader: { _ in },
            unloader: { _ in },
            observesMemoryPressure: false
        )
    }

    @Test("live models load on the Neural Engine until the setting says otherwise")
    func neuralEngineByDefault() async throws {
        let loads = Awaitable<[LiveComputeUnits]>([])
        let cache = Self.cache(loads: loads)

        let lease = try await cache.borrow(Self.tiny, store: Self.makeStore())
        await lease.release()

        #expect(loads.value == [.neuralEngine])
        #expect(StreamingModelCache.whisperOptions(for: .neuralEngine) == nil, "WhisperKit's own defaults, as before")
    }

    @Test("a change drops the idle model, so the next borrow loads it again on the new units")
    func changeReloadsAnIdleModel() async throws {
        let loads = Awaitable<[LiveComputeUnits]>([])
        let cache = Self.cache(loads: loads)
        let store = Self.makeStore()
        let first = try await cache.borrow(Self.tiny, store: store)
        await first.release()

        await cache.setComputeUnits(.graphics)
        #expect(await cache.residentModelNames().isEmpty)
        let second = try await cache.borrow(Self.tiny, store: store)
        await second.release()

        #expect(loads.value == [.neuralEngine, .graphics])
        #expect(second.shared.kit !== first.shared.kit)
    }

    @Test("a model in use keeps running until its take lets go, then loads again on the new units")
    func changeWaitsForTheLease() async throws {
        let loads = Awaitable<[LiveComputeUnits]>([])
        let cache = Self.cache(loads: loads)
        let store = Self.makeStore()
        let held = try await cache.borrow(Self.tiny, store: store)

        await cache.setComputeUnits(.processor)
        #expect(await cache.residentModelNames() == [Self.tiny])
        await held.release()
        #expect(await cache.residentModelNames().isEmpty)

        let next = try await cache.borrow(Self.tiny, store: store)
        await next.release()
        #expect(loads.value == [.neuralEngine, .processor])
    }

    @Test("choosing the units already in use keeps the loaded model")
    func sameChoiceKeepsTheModel() async throws {
        let loads = Awaitable<[LiveComputeUnits]>([])
        let cache = Self.cache(loads: loads)
        let store = Self.makeStore()
        let first = try await cache.borrow(Self.tiny, store: store)
        await first.release()

        await cache.setComputeUnits(.neuralEngine)

        #expect(await cache.residentModelNames() == [Self.tiny])
    }

    @Test("Parakeet live models load on the chosen units too")
    func parakeetFollows() async throws {
        let parakeetLoads = Awaitable<[LiveComputeUnits]>([])
        let cache = Self.cache(loads: Awaitable([]), parakeetLoads: parakeetLoads)
        await cache.setComputeUnits(.graphics)

        let lease = try await cache.borrow(Self.parakeet, store: Self.makeStore())
        await lease.release()

        #expect(parakeetLoads.value == [.graphics])
    }

    @Test("each choice maps to the units Whisper and Parakeet are given")
    func unitsPerChoice() throws {
        let graphics = try #require(StreamingModelCache.whisperOptions(for: .graphics))
        #expect(graphics.audioEncoderCompute == .cpuAndGPU)
        #expect(graphics.textDecoderCompute == .cpuAndGPU)
        let processor = try #require(StreamingModelCache.whisperOptions(for: .processor))
        #expect(processor.melCompute == .cpuOnly)
        #expect(processor.audioEncoderCompute == .cpuOnly)
        #expect(processor.textDecoderCompute == .cpuOnly)

        #expect(ParakeetTranscriber.computeUnits(for: .neuralEngine) == nil)
        #expect(ParakeetTranscriber.computeUnits(for: .graphics) == .cpuAndGPU)
        #expect(ParakeetTranscriber.computeUnits(for: .processor) == .cpuOnly)
    }
}
