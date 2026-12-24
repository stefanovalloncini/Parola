import AVFoundation
import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Engine helper")
struct EngineHelperTests {
    /// A helper run in this process behind JSON, its events handed back in order on a queue, as the XPC connection does.
    private final class FakeHelper: HelperChannel {
        private let service: EngineHelperService
        private let gone: OSAllocatedUnfairLock<Bool>
        private let queue = DispatchQueue(label: "fake-helper")
        private let ended: @Sendable () -> Void

        init(
            makeTranscriber: @escaping EngineHelperService.MakeTranscriber,
            languageEngine: (any LocalModelEngine)? = nil,
            receive: @escaping @Sendable (HelperEvent) -> Void,
            ended: @escaping @Sendable () -> Void
        ) {
            let gone = OSAllocatedUnfairLock(initialState: false)
            let queue = queue
            self.gone = gone
            self.ended = ended
            self.service = EngineHelperService(
                makeTranscriber: makeTranscriber,
                languageEngine: languageEngine,
                idleExit: .seconds(600),
                callYield: CallYield(),
                send: { event in
                    guard !gone.withLock({ $0 }),
                          let data = HelperCoding.encode(event),
                          let decoded = HelperCoding.decode(HelperEvent.self, from: data)
                    else { return false }
                    queue.async { if !gone.withLock({ $0 }) { receive(decoded) } }
                    return true
                },
                exit: {}
            )
        }

        func send(_ request: HelperRequest) {
            guard !gone.withLock({ $0 }),
                  let data = HelperCoding.encode(request),
                  let decoded = HelperCoding.decode(HelperRequest.self, from: data)
            else { return }
            service.receive(decoded)
        }

        func terminate() {
            die()
        }

        /// Ends the helper as a crash does: nothing more arrives from it, and the app hears it went.
        func die() {
            gone.withLock { $0 = true }
            let ended = ended
            queue.async { ended() }
        }
    }

    /// Hands each request to `onSend` and answers nothing itself.
    private struct ScriptedChannel: HelperChannel {
        let onSend: @Sendable (HelperRequest) -> Void

        func send(_ request: HelperRequest) { onSend(request) }
        func terminate() {}
    }

    /// A model that answers until it is told to stop, saying when it starts.
    private struct EndlessEngine: LocalModelEngine {
        let started: AsyncStream<Void>.Continuation

        func load(_ model: LocalLanguageModel, from file: URL) throws -> any LocalModelSession {
            Session(started: started)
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
                started.yield()
                while !shouldStop() { Thread.sleep(forTimeInterval: 0.001) }
            }
        }
    }

    private final class Recorder: Sendable {
        let partials = OSAllocatedUnfairLock<[String]>(initialState: [])
        let progress = OSAllocatedUnfairLock<[Double]>(initialState: [])
        let stages = OSAllocatedUnfairLock<[TranscribeStage]>(initialState: [])
        let progressed: AsyncStream<Void>.Continuation
        let progressedStream: AsyncStream<Void>

        init() {
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            progressedStream = stream
            progressed = continuation
        }

        var handlers: TranscribeHandlers {
            TranscribeHandlers(
                onPartial: { text in self.partials.withLock { $0.append(text) } },
                onProgress: { seconds in
                    self.progress.withLock { $0.append(seconds) }
                    self.progressed.yield()
                },
                onStage: { stage in self.stages.withLock { $0.append(stage) } }
            )
        }
    }

    /// Half a second of 44.1 kHz stereo silence, as a file the person picked.
    private static func pickedFile(in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("talk.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050))
        buffer.frameLength = 22_050
        try file.write(from: buffer)
        return url
    }

    @Test(
        "a transcription in the helper reads the app's copy of the audio, streams its progress and ends; a helper that dies twice under a job fails only that job, and the next starts a new helper",
        .timeLimit(.minutes(1))
    )
    func helperRunsStreamAndSurviveACrash() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let audioFolder = folder.appendingPathComponent("helper-audio", isDirectory: true)
        let file = try Self.pickedFile(in: folder)
        let read = MockTranscriberLog()
        let quick = MockTranscriberResponse(
            segments: [TranscriptSegmentSeed(start: 0, end: 1.5, text: "Hello from the helper.")],
            partials: ["Hello from"],
            progressSeconds: [1.5],
            durationSeconds: 1.5,
            modelName: "tiny",
            log: read
        )
        let gate = MockTranscriberGate()
        defer { Task { await gate.open() } }
        let stuck = MockTranscriberResponse(partials: ["Half"], progressSeconds: [2], modelName: "tiny", gate: gate)
        let makeTranscriber: EngineHelperService.MakeTranscriber = { engine, _ in
            MockTranscriber.make(response: engine == .whisperKit ? quick : stuck, clock: ContinuousClock())
        }
        let helpers = OSAllocatedUnfairLock<[FakeHelper]>(initialState: [])
        let link = EngineHelperLink(audioFolder: audioFolder, callYield: CallYield()) { receive, ended in
            let helper = FakeHelper(makeTranscriber: makeTranscriber, receive: receive, ended: ended)
            helpers.withLock { $0.append(helper) }
            return helper
        }
        let store = ModelStore(modelsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let registry = EngineRegistry(mocks: MockTranscriberRegistry(), host: link)
        await ParolaCoreBootstrap.registerBuiltInEngines(registry: registry)

        let whisper = try await registry.transcriber(for: .whisperKit, store: store)
        let first = Recorder()
        try await whisper.load(model: "tiny")
        let transcript = try await whisper.transcribe(url: file, options: TranscriptionOptions(language: "en"), handlers: first.handlers)
        #expect(transcript.text == "Hello from the helper.")
        #expect(transcript.sourceURL == file)
        #expect(first.partials.withLock { $0 } == ["Hello from"])
        #expect(first.progress.withLock { $0 } == [1.5])
        #expect(first.stages.withLock { $0 } == [.preparingAudio, .transcribing])
        #expect(await whisper.loadedModelName() == "tiny")
        let copy = try #require(await read.urls.first)
        #expect(copy != file)
        #expect(copy.deletingLastPathComponent().standardizedFileURL == audioFolder.standardizedFileURL)
        #expect(!FileManager.default.fileExists(atPath: copy.path))

        let parakeet = try await registry.transcriber(for: .parakeet, store: store)
        let second = Recorder()
        try await parakeet.load(model: "tiny")
        let dying = Task { try await parakeet.transcribe(url: file, options: TranscriptionOptions(), handlers: second.handlers) }
        for await _ in second.progressedStream { break }
        try #require(helpers.withLock { $0.count } == 1)
        helpers.withLock { $0[0] }.die()
        for await _ in second.progressedStream { break }
        try #require(helpers.withLock { $0.count } == 2)
        helpers.withLock { $0[1] }.die()
        await #expect(throws: EngineHelperError.transcriptionStopped) { try await dying.value }
        #expect(second.partials.withLock { $0 } == ["Half", "Half"])
        #expect(await whisper.loadedModelName() == nil)

        try await whisper.load(model: "tiny")
        let again = try await whisper.transcribe(url: file, options: TranscriptionOptions(), handlers: Recorder().handlers)
        #expect(again.text == "Hello from the helper.")
        #expect(helpers.withLock { $0.count } == 3)

        let third = Recorder()
        let saved = Task { try await parakeet.transcribe(url: file, options: TranscriptionOptions(), handlers: third.handlers) }
        for await _ in third.progressedStream { break }
        helpers.withLock { $0[2] }.die()
        for await _ in third.progressedStream { break }
        await gate.open()
        #expect(try await saved.value.modelName == "tiny")
        #expect(third.stages.withLock { $0 } == [.preparingAudio, .transcribing, .preparingAudio, .transcribing])
    }

    @Test("letting go of a speech model while the language model answers holds up no job behind it", .timeLimit(.minutes(1)))
    func releaseDoesNotWaitForAnAnswer() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("model.gguf")
        try Data("weights".utf8).write(to: file)
        let (started, startedNow) = AsyncStream<Void>.makeStream()
        let link = EngineHelperLink(audioFolder: folder, callYield: CallYield()) { receive, ended in
            FakeHelper(
                makeTranscriber: { _, _ in
                    MockTranscriber.make(response: MockTranscriberResponse(modelName: "tiny"), clock: ContinuousClock())
                },
                languageEngine: EndlessEngine(started: startedNow), receive: receive, ended: ended
            )
        }
        let model = LocalLanguageModel.qwen3_5_4B
        let question = HelperWork.generate(
            owner: link.newOwner(), model: model.id, file: file, prompt: LocalPrompt(parts: [.text("Hello")]), maxTokens: 16,
            sampling: model.sampling
        )
        let answer = Task { try await link.run(question) }
        for await _ in started { break }

        let speech = link.newOwner()
        _ = try await link.run(.loadSpeechModel(owner: speech, engine: .whisperKit, model: "tiny", models: folder))
        link.release(speech)
        _ = try await link.run(.loadSpeechModel(owner: link.newOwner(), engine: .parakeet, model: "tiny", models: folder))

        answer.cancel()
        await #expect(throws: CancellationError.self) { try await answer.value }
    }

    @Test("a job cancelled on its way from an ended helper to the next one ends as cancelled and never starts there", .timeLimit(.minutes(1)))
    func cancelBetweenTwoHelpers() async throws {
        let tasks = OSAllocatedUnfairLock<[Int: Task<EngineHelperLink.Outcome, any Error>]>(initialState: [:])
        let ends = OSAllocatedUnfairLock<[@Sendable () -> Void]>(initialState: [])
        let moved = OSAllocatedUnfairLock<[Int]>(initialState: [])
        let (sent, sentNow) = AsyncStream<Void>.makeStream()
        let link = EngineHelperLink(audioFolder: FileManager.default.temporaryDirectory, callYield: CallYield()) { receive, ended in
            let helper = ends.withLock { ends in
                ends.append(ended)
                return ends.count
            }
            return ScriptedChannel { request in
                guard case .start(let job, let work, _) = request else { return }
                if helper == 1 {
                    receive(.pong(0))
                    sentNow.yield()
                } else {
                    moved.withLock { $0.append(work.owner) }
                    for (owner, task) in tasks.withLock({ $0 }) where owner != work.owner { task.cancel() }
                    receive(.finished(job: job, nil))
                }
            }
        }
        let running = Dictionary(uniqueKeysWithValues: [1, 2].map { owner in
            (owner, Task { try await link.run(.unloadSpeechModel(owner: owner)) })
        })
        tasks.withLock { $0 = running }
        for await _ in sent.prefix(2) {}

        ends.withLock { $0[0] }()

        let first = try #require(moved.withLock { $0.first })
        _ = try await running[first]?.value
        await #expect(throws: CancellationError.self) { try await running[3 - first]?.value }
        #expect(moved.withLock { $0 } == [first])
    }
}
