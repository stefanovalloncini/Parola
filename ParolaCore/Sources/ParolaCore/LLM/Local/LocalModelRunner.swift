import Foundation
import os

/// Loads a model file and runs it: llama.cpp in the app, a stand-in in tests. Its calls block, so only the runner makes them.
public protocol LocalModelEngine: Sendable {
    func load(_ model: LocalLanguageModel, from file: URL) throws -> any LocalModelSession
}

/// One loaded model with its context, used by the runner alone.
public protocol LocalModelSession: AnyObject {
    /// Answers `prompt` until the model ends its turn, `maxTokens` run out or `shouldStop` says so, handing each piece of text to `emit`.
    func generate(
        _ prompt: LocalPrompt,
        maxTokens: Int,
        sampling: LocalLanguageModel.Sampling,
        shouldStop: () -> Bool,
        emit: (String) -> Void
    ) throws
}

public enum LocalModelError: Error, LocalizedError, Equatable, Sendable {
    case notDownloaded(model: String)
    case loadFailed(model: String)
    case promptTooLong(tokens: Int, limit: Int)
    case generationFailed(code: Int32)
    case notInThisBuild

    public var errorDescription: String? {
        switch self {
        case .notDownloaded(let model): return "\(model) isn't downloaded. Download it in Settings › AI Services."
        case .loadFailed(let model): return "\(model) couldn't be loaded. Delete it in Settings › AI Services and download it again."
        case .promptTooLong(let tokens, let limit): return "The text is too long for the model: \(tokens) tokens, \(limit) at most."
        case .generationFailed(let code): return "The model stopped with error \(code)."
        case .notInThisBuild: return "Models downloaded to this Mac answer only in the Parola app."
        }
    }
}

/// Keeps at most one model loaded: it loads on first use, and goes after a few idle minutes or when macOS warns of memory
/// pressure. Generations run one at a time on the runner's own thread, so a long one never holds a thread of the shared pool.
public actor LocalModelRunner {
    public static let idleTimeout: Duration = .seconds(300)

    private let engine: any LocalModelEngine
    private let executor = DispatchSerialQueue(label: "app.parola.local-model", qos: .userInitiated)
    private let idleTimeout: Duration
    private let clock: any Clock<Duration>
    private let watchesMemoryPressure: Bool
    private var loaded: (id: String, session: any LocalModelSession)?
    private var idle = IdleUnloadTimer()
    private var pressureSource: (any DispatchSourceMemoryPressure)?

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        executor.asUnownedSerialExecutor()
    }

    public init(
        engine: any LocalModelEngine,
        idleTimeout: Duration = LocalModelRunner.idleTimeout,
        clock: any Clock<Duration> = ContinuousClock(),
        watchesMemoryPressure: Bool = true
    ) {
        self.engine = engine
        self.idleTimeout = idleTimeout
        self.clock = clock
        self.watchesMemoryPressure = watchesMemoryPressure
    }

    deinit {
        pressureSource?.cancel()
    }

    public func isLoaded(_ model: LocalLanguageModel) -> Bool {
        loaded?.id == model.id
    }

    /// Runs one generation, loading `model` from `file` first when it isn't loaded. Synchronous inside the actor, so a
    /// second caller waits its turn; a cancelled caller stops at its next token and leaves the model loaded for the next.
    public func generate(
        _ prompt: LocalPrompt,
        model: LocalLanguageModel,
        file: URL,
        emit: @Sendable (String) -> Void
    ) throws {
        try Task.checkCancellation()
        idle.disarm()
        defer { scheduleIdleUnload() }
        let session = try session(for: model, at: file)
        try session.generate(
            prompt,
            maxTokens: model.maxAnswerTokens,
            sampling: model.sampling,
            shouldStop: { Task.isCancelled },
            emit: emit
        )
        try Task.checkCancellation()
    }

    public func unload() {
        idle.disarm()
        guard loaded != nil else { return }
        loaded = nil
        ParolaLog.info(.ai, "local language model unloaded")
    }

    private func session(for model: LocalLanguageModel, at file: URL) throws -> any LocalModelSession {
        if let loaded, loaded.id == model.id { return loaded.session }
        loaded = nil
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw LocalModelError.notDownloaded(model: model.displayName)
        }
        let started = ContinuousClock.now
        let session = try engine.load(model, from: file)
        loaded = (model.id, session)
        ParolaLog.info(.ai, "local language model loaded", [.elapsed: .duration(started.duration(to: .now))])
        watchMemoryPressure()
        return session
    }

    private func scheduleIdleUnload() {
        guard loaded != nil else { return }
        idle.arm(after: idleTimeout, clock: clock) { [weak self] epoch in
            await self?.unloadIfIdle(epoch)
        }
    }

    private func unloadIfIdle(_ epoch: Int) {
        guard idle.isCurrent(epoch) else { return }
        unload()
    }

    private func watchMemoryPressure() {
        guard watchesMemoryPressure, pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global())
        source.setEventHandler { [weak self] in
            Task { await self?.unload() }
        }
        source.activate()
        pressureSource = source
    }
}

/// A downloaded model as a `LanguageModel`, answering through the runner. `waitForRoom` holds back a first load while the
/// Mac lacks the memory for it.
public struct LocalChatModel: LanguageModel {
    private let model: LocalLanguageModel
    private let file: URL
    private let instructions: String
    private let runner: LocalModelRunner
    private let waitForRoom: @Sendable () async throws -> Void

    public init(
        model: LocalLanguageModel,
        file: URL,
        instructions: String,
        runner: LocalModelRunner,
        waitForRoom: @escaping @Sendable () async throws -> Void = {}
    ) {
        self.model = model
        self.file = file
        self.instructions = instructions
        self.runner = runner
        self.waitForRoom = waitForRoom
    }

    public func respond(history: [ChatTurn]) async throws -> String {
        let text = OSAllocatedUnfairLock(initialState: "")
        try await run(history) { piece in text.withLock { $0 += piece } }
        return text.withLock { $0 }
    }

    public func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(history) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ history: [ChatTurn], emit: @escaping @Sendable (String) -> Void) async throws {
        guard history.last?.role == .user else {
            throw LanguageModelFactory.Failure.notAvailable(FixedFailureText.historyMustEndWithUserTurn)
        }
        if !(await runner.isLoaded(model)) {
            try await waitForRoom()
        }
        try await runner.generate(model.prompt(instructions: instructions, history: history), model: model, file: file, emit: emit)
    }
}
