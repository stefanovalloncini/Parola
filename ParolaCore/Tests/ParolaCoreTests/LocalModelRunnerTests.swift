import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Local model runner")
struct LocalModelRunnerTests {
    /// Answers "forever" until it is told to stop, saying when it starts, "long" with a cut reply, and anything else with "done".
    private struct StandInEngine: LocalModelEngine {
        let loads: OSAllocatedUnfairLock<Int>
        let started: AsyncStream<Void>.Continuation

        func load(_ model: LocalLanguageModel, from file: URL) throws -> any LocalModelSession {
            loads.withLock { $0 += 1 }
            return Session(started: started)
        }

        final class Session: LocalModelSession {
            let started: AsyncStream<Void>.Continuation

            init(started: AsyncStream<Void>.Continuation) {
                self.started = started
            }

            func generate(
                _ prompt: LocalPrompt,
                maxTokens: Int,
                sampling: LocalLanguageModel.Sampling,
                shouldStop: () -> Bool,
                emit: (String) -> Void
            ) throws {
                if prompt.parts.contains(.text("long")) {
                    emit("half")
                    throw ReplyCutOff()
                }
                guard prompt.parts.contains(.text("forever")) else { return emit("done") }
                started.yield()
                while !shouldStop() {
                    emit("x")
                    Thread.sleep(forTimeInterval: 0.001)
                }
            }
        }
    }

    @Test("a cancelled generation stops and the next one runs on the model still loaded", .timeLimit(.minutes(1)))
    func cancelledGenerationFreesTheRunner() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("model.gguf")
        try Data("weights".utf8).write(to: file)

        let loads = OSAllocatedUnfairLock(initialState: 0)
        let (started, startedNow) = AsyncStream<Void>.makeStream()
        let runner = LocalModelRunner(engine: StandInEngine(loads: loads, started: startedNow), watchesMemoryPressure: false)
        let model = LocalChatModel(model: .qwen3_5_4B, file: file, instructions: "Be brief.", runner: runner)

        let endless = Task { try await model.respond(to: "forever") }
        for await _ in started { break }
        endless.cancel()
        await #expect(throws: CancellationError.self) { try await endless.value }

        #expect(try await model.respond(to: "hello") == "done")
        #expect(loads.withLock { $0 } == 1)
        #expect(runner.isLoaded(.qwen3_5_4B))

        await #expect(throws: ReplyCutOff.self) { try await model.respond(to: "long") }
        let crossed = try JSONDecoder().decode(HelperFailure.self, from: JSONEncoder().encode(HelperFailure(ReplyCutOff())))
        #expect(crossed.error is ReplyCutOff)

        await runner.unload()
        let ranWhileLoading = OSAllocatedUnfairLock(initialState: false)
        runner.reportActivity { now in
            if now.running, now.loaded == nil { ranWhileLoading.withLock { $0 = true } }
        }
        await runner.prepare(.qwen3_5_4B, file: file)
        #expect(ranWhileLoading.withLock { $0 }, "a quit waits for a load under way")
        #expect(runner.isLoaded(.qwen3_5_4B))
        #expect(try await model.respond(to: "hello") == "done")
        #expect(loads.withLock { $0 } == 2, "a model loaded ahead isn't loaded again for its call")
    }
}
