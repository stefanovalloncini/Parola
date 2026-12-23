import Foundation
import os

/// Loads a model file and runs it: llama.cpp in the app, a stand-in in tests. Its calls block, so only the runner makes them.
public protocol LocalModelEngine: Sendable {
    func load(_ model: LocalLanguageModel, from file: URL) throws -> any LocalModelSession
}

/// One loaded model with its context, used by the runner alone.
public protocol LocalModelSession: AnyObject {
    /// Answers `prompt` until the model ends its turn or `shouldStop` says so, handing each piece of text to `emit`.
    /// Throws ``ReplyCutOff`` when `maxTokens` or the window run out before the model ends its turn.
    func generate(
        _ prompt: LocalPrompt,
        maxTokens: Int,
        sampling: LocalLanguageModel.Sampling,
        shouldStop: () -> Bool,
        emit: (String) -> Void
    ) throws
}

public enum LocalModelError: Error, LocalizedError, Equatable, Sendable, Codable {
    case notDownloaded(model: String)
    case loadFailed(model: String)
    case promptTooLong(tokens: Int, limit: Int)
    case generationFailed(code: Int32)
    case notInThisBuild

    public var errorDescription: String? {
        switch self {
        case .notDownloaded(let model): return "\(model) isn't downloaded. Download it in Settings › AI › AI Services."
        case .loadFailed(let model): return "\(model) couldn't be loaded. Delete it in Settings › AI › AI Services and download it again."
        case .promptTooLong(let tokens, let limit): return "The text is too long for the model: \(tokens) tokens, \(limit) at most."
        case .generationFailed(let code): return "The model stopped with error \(code)."
        case .notInThisBuild: return "Models downloaded to this Mac answer only in the Parola app."
        }
    }
}

/// Keeps at most one model loaded: it loads on first use and goes after a few idle minutes, or soon after the job in
/// hand when macOS warns of memory pressure. Generations run one at a time on the runner's own thread, so a long one
/// never holds a thread of the shared pool.
public actor LocalModelRunner {
    public static let idleTimeout: Duration = .seconds(300)
    /// After a pressure warning, the gap that ends a job: the calls of one summary follow each other within it.
    public static let pressureGrace: Duration = .seconds(15)

    /// What the runner is doing, for a view to show; `serial` orders reports that reach it out of order.
    public struct Activity: Sendable, Equatable {
        public var loaded: String?
        public var running = false
        public var waiting = 0
        public var serial = 0

        public init() {}
    }

    private enum Stop {
        case none, interrupted, terminated
    }

    private struct Shared {
        var activity = Activity()
        var stop = Stop.none
        var report: (@Sendable (Activity) -> Void)?
    }

    private let engine: any LocalModelEngine
    private let executor = DispatchSerialQueue(label: "app.parola.local-model", qos: .userInitiated)
    private let idleTimeout: Duration
    private let clock: any Clock<Duration>
    private let watchesMemoryPressure: Bool
    private nonisolated let shared = OSAllocatedUnfairLock(initialState: Shared())
    private var session: (any LocalModelSession)?
    private var idle = IdleUnloadTimer()
    private var unloadsSoon = false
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

    public nonisolated func isLoaded(_ model: LocalLanguageModel) -> Bool {
        shared.withLock { $0.activity.loaded == model.id }
    }

    public nonisolated var activity: Activity {
        shared.withLock { $0.activity }
    }

    /// Hands every change of ``Activity`` to `report`, from the runner's thread.
    public nonisolated func reportActivity(to report: @escaping @Sendable (Activity) -> Void) {
        let now = shared.withLock { state in
            state.report = report
            return state.activity
        }
        report(now)
    }

    /// For a delete: stops the generation in flight at its next token, and those already queued, each ending as a model
    /// that isn't downloaded. The model stays until ``unload()``.
    public nonisolated func interrupt() {
        shared.withLock { if $0.stop == .none { $0.stop = .interrupted } }
    }

    /// For a quit: stops the generation in flight and refuses every later one. Await ``unload()`` to free the model.
    public nonisolated func terminate() {
        shared.withLock { $0.stop = .terminated }
    }

    /// Runs one generation, loading `model` from `file` first when it isn't loaded. A cancelled or interrupted caller
    /// stops at its next token, and a call queued behind a long one waits its turn.
    public nonisolated func generate(
        _ prompt: LocalPrompt,
        model: LocalLanguageModel,
        file: URL,
        emit: @escaping @Sendable (String) -> Void
    ) async throws {
        change { $0.activity.waiting += 1 }
        try await run(prompt, model: model, file: file, emit: emit)
    }

    /// Loads `model` ahead of the call that will need it, unless a call is running or waiting. Its idle time starts over, as
    /// after a call, also when it was loaded already.
    public nonisolated func prepare(_ model: LocalLanguageModel, file: URL) async {
        let now = activity
        guard !now.running, now.waiting == 0 else { return }
        await load(model, file: file)
    }

    private func load(_ model: LocalLanguageModel, file: URL) {
        change { $0.activity.running = true }
        defer { change { $0.activity.running = false } }
        idle.disarm()
        defer { scheduleIdleUnload() }
        do {
            try checkStop(model)
            _ = try session(for: model, at: file)
        } catch {
            ParolaLog.notice(.ai, "local language model couldn't be loaded ahead of its call", [.error: .error(error)])
        }
    }

    public func unload() {
        idle.disarm()
        unloadsSoon = false
        shared.withLock { if $0.stop == .interrupted { $0.stop = .none } }
        dropSession()
    }

    /// Frees the model, then runs `work` before any other call can load it again: for deleting its file.
    public func unload<T: Sendable>(then work: @Sendable () throws -> T) rethrows -> T {
        unload()
        return try work()
    }

    /// Synchronous inside the actor, so nothing else runs on the model until it returns.
    private func run(_ prompt: LocalPrompt, model: LocalLanguageModel, file: URL, emit: @Sendable (String) -> Void) throws {
        change {
            $0.activity.waiting -= 1
            $0.activity.running = true
        }
        defer { change { $0.activity.running = false } }
        try checkStop(model)
        idle.disarm()
        defer { scheduleIdleUnload() }
        let session = try session(for: model, at: file)
        do {
            try session.generate(
                prompt,
                maxTokens: model.maxAnswerTokens,
                sampling: model.sampling,
                shouldStop: { [shared] in Task.isCancelled || shared.withLock { $0.stop != .none } },
                emit: emit
            )
        } catch let error as LocalModelError {
            if case .generationFailed = error { dropSession() }
            throw error
        } catch is CancellationError {
            try checkStop(model)
            throw CancellationError()
        }
        try checkStop(model)
    }

    private func checkStop(_ model: LocalLanguageModel) throws {
        try Task.checkCancellation()
        switch shared.withLock({ $0.stop }) {
        case .none: return
        case .interrupted: throw LocalModelError.notDownloaded(model: model.displayName)
        case .terminated: throw CancellationError()
        }
    }

    private func session(for model: LocalLanguageModel, at file: URL) throws -> any LocalModelSession {
        if let session, shared.withLock({ $0.activity.loaded == model.id }) { return session }
        dropSession()
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw LocalModelError.notDownloaded(model: model.displayName)
        }
        let started = ContinuousClock.now
        let loaded = try engine.load(model, from: file)
        session = loaded
        change { $0.activity.loaded = model.id }
        ParolaLog.info(.ai, "local language model loaded", [.elapsed: .duration(started.duration(to: .now))])
        watchMemoryPressure()
        return loaded
    }

    private func dropSession() {
        guard session != nil else { return }
        session = nil
        change { $0.activity.loaded = nil }
        ParolaLog.info(.ai, "local language model unloaded")
    }

    private func scheduleIdleUnload() {
        guard session != nil else { return }
        idle.arm(after: unloadsSoon ? Self.pressureGrace : idleTimeout, clock: clock) { [weak self] epoch in
            await self?.unloadIfIdle(epoch)
        }
    }

    private func unloadIfIdle(_ epoch: Int) {
        guard idle.isCurrent(epoch) else { return }
        unload()
    }

    /// Runs after the call in hand, so a job's next call keeps the model; the model goes once the job is over.
    private func memoryPressureWarned() {
        guard session != nil else { return }
        unloadsSoon = true
        scheduleIdleUnload()
    }

    private func watchMemoryPressure() {
        guard watchesMemoryPressure, pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global())
        source.setEventHandler { [weak self] in
            Task { await self?.memoryPressureWarned() }
        }
        source.activate()
        pressureSource = source
    }

    private nonisolated func change(_ edit: @Sendable (inout Shared) -> Void) {
        let (activity, report) = shared.withLock { state -> (Activity, (@Sendable (Activity) -> Void)?) in
            edit(&state)
            state.activity.serial += 1
            return (state.activity, state.report)
        }
        report?(activity)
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
        try await ReplyReader.whole { try await run(history, emit: $0) }
    }

    public func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        ReplyReader.stream { try await run(history, emit: $0) }
    }

    private func run(_ history: [ChatTurn], emit: @escaping @Sendable (String) -> Void) async throws {
        guard history.last?.role == .user else {
            throw LanguageModelFactory.Failure.notAvailable(FixedFailureText.historyMustEndWithUserTurn)
        }
        if !runner.isLoaded(model) {
            try await waitForRoom()
        }
        try await runner.generate(model.prompt(instructions: instructions, history: history), model: model, file: file, emit: emit)
    }
}
