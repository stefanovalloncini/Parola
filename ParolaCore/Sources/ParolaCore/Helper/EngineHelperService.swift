import Foundation
import os

/// The helper process's end: runs the jobs the app sends, in the order they arrive, and reports back through `send`.
/// It exits `idleExit` after it last held a job or a loaded model: the app's own rules unload the models.
actor EngineHelperService {
    typealias MakeTranscriber = @Sendable (EngineID, ModelStore) async throws -> any Transcriber
    /// Hands an event to the app; false when it couldn't be sent.
    typealias Send = @Sendable (HelperEvent) -> Bool

    private let makeTranscriber: MakeTranscriber
    private let languageModels: LanguageModelHost?
    private let send: Send
    private let idleExit: Duration
    private let exit: @Sendable () -> Void
    private let callYield: CallYield
    private let inbox: AsyncStream<Incoming>.Continuation
    private var transcribers: [Int: any Transcriber] = [:]
    private var stores: [URL: ModelStore] = [:]
    private var jobs: [Int: (owner: Int, task: Task<Void, Never>)] = [:]
    private var whenDone: [Int: @Sendable () -> Void] = [:]
    /// Cancels that came before their job's start: the app sends a start and a cancel from different threads.
    private var cancelledBeforeStart: Set<Int> = []
    private var idle = IdleUnloadTimer()
    private var exiting = false

    init(
        makeTranscriber: @escaping MakeTranscriber,
        languageEngine: (any LocalModelEngine)?,
        idleExit: Duration = EngineHelperLink.idleExit,
        callYield: CallYield = .shared,
        send: @escaping Send,
        exit: @escaping @Sendable () -> Void
    ) {
        self.makeTranscriber = makeTranscriber
        self.languageModels = languageEngine.map(LanguageModelHost.init)
        self.idleExit = idleExit
        self.callYield = callYield
        self.send = send
        self.exit = exit
        let (requests, inbox) = AsyncStream.makeStream(of: Incoming.self)
        self.inbox = inbox
        callYield.observe { _ = send(.yieldingRuns(callYield.current.runs)) }
        Task { await self.serve(requests) }
        Task { await self.exitOnceEmpty() }
    }

    /// The engines Parola registers, each built in this process.
    static func builtInTranscriber(registry: EngineRegistry) -> MakeTranscriber {
        { engine, store in
            if await registry.registeredEngines().isEmpty {
                await ParolaCoreBootstrap.registerBuiltInEngines(registry: registry)
            }
            return try await registry.transcriber(for: engine, store: store)
        }
    }

    private struct Incoming: Sendable {
        let request: HelperRequest
        let whenDone: (@Sendable () -> Void)?
    }

    /// Takes each request as it arrives; a ping is answered at once, the rest in order. A job's `whenDone` is called once
    /// it has ended: XPC keeps the helper at the app's priority until then.
    nonisolated func receive(_ request: HelperRequest, whenDone: (@Sendable () -> Void)? = nil) {
        if case .ping(let serial) = request {
            _ = send(.pong(serial))
            whenDone?()
        } else {
            inbox.yield(Incoming(request: request, whenDone: whenDone))
        }
    }

    /// For the app's connection ending: frees the models, then exits.
    func shutdown() async {
        guard !exiting else { return }
        exiting = true
        idle.disarm()
        for (_, job) in jobs { job.task.cancel() }
        for done in whenDone.values { done() }
        whenDone = [:]
        for transcriber in transcribers.values { await transcriber.unload() }
        transcribers = [:]
        languageModels?.releaseAll()
        exit()
    }

    private func serve(_ requests: AsyncStream<Incoming>) async {
        for await incoming in requests {
            if case .start(let job, _, _) = incoming.request, !exiting, let done = incoming.whenDone {
                whenDone[job] = done
            } else {
                incoming.whenDone?()
            }
            await handle(incoming.request)
        }
    }

    private func handle(_ request: HelperRequest) async {
        switch request {
        case .start(let job, let work, let languages):
            // A job that arrives while the helper exits is never started, so the app sends it to the next helper.
            guard !exiting else { return }
            idle.disarm()
            PreferredLanguages.use(preferred: languages.preferred, locale: languages.locale)
            _ = send(.started(job: job))
            if cancelledBeforeStart.remove(job) != nil {
                _ = send(.failed(job: job, .cancelled))
                whenDone.removeValue(forKey: job)?()
                return await exitOnceEmpty()
            }
            jobs[job] = (work.owner, Task(priority: .userInitiated) { await self.run(job, work) })
        case .cancel(let job):
            guard let running = jobs[job] else {
                cancelledBeforeStart.insert(job)
                return
            }
            running.task.cancel()
            await transcribers[running.owner]?.cancelInFlight()
        case .release(let owner):
            await languageModels?.release(owner)
            if let transcriber = transcribers.removeValue(forKey: owner), !jobs.values.contains(where: { $0.owner == owner }) {
                await transcriber.unload()
            }
            await exitOnceEmpty()
        case .callActive(let active):
            callYield.setCallActive(active)
        case .ping:
            break
        }
    }

    private func run(_ job: Int, _ work: HelperWork) async {
        let outcome: HelperEvent
        do {
            outcome = .finished(job: job, try await perform(job, work))
        } catch {
            outcome = .failed(job: job, HelperFailure(await loadFailure(error, of: work)))
        }
        if !send(outcome) {
            _ = send(.failed(job: job, .stopped))
        }
        jobs[job] = nil
        whenDone.removeValue(forKey: job)?()
        await exitOnceEmpty()
    }

    private func perform(_ job: Int, _ work: HelperWork) async throws -> Transcript? {
        switch work {
        case .loadSpeechModel(let owner, let engine, let model, let models):
            try await transcriber(owner, engine, models).load(model: model)
            return nil
        case .transcribe(let owner, let engine, let model, let models, let file, let options):
            let transcriber = try await transcriber(owner, engine, models)
            if await transcriber.loadedModelName() != model { try await transcriber.load(model: model) }
            try Task.checkCancellation()
            return try await transcriber.transcribe(url: file, options: options, handlers: handlers(for: job))
        case .unloadSpeechModel(let owner):
            await transcribers[owner]?.unload()
            return nil
        case .loadLanguageModel(let owner, let model, let file):
            try await languageModelHost().load(owner: owner, model: try languageModel(model), file: file)
            return nil
        case .generate(let owner, let model, let file, let prompt, let maxTokens, let sampling):
            let send = send
            try await languageModelHost().generate(
                owner: owner, model: try languageModel(model), file: file, prompt: prompt, maxTokens: maxTokens, sampling: sampling
            ) { piece in _ = send(.progress(job: job, .text(piece))) }
            return nil
        }
    }

    /// A model macOS keeps this process from opening fails as damaged files do, but downloading it again wouldn't help.
    private func loadFailure(_ error: any Error, of work: HelperWork) async -> any Error {
        let model: String
        let file: URL
        switch (work, error) {
        case (.loadSpeechModel(_, _, let name, let models), ParolaError.modelLoadFailed),
             (.transcribe(_, _, let name, let models, _, _), ParolaError.modelLoadFailed):
            guard let store = stores[models] else { return error }
            (model, file) = (name, store.installedURL(for: name))
        case (.loadLanguageModel(_, _, let path), LocalModelError.loadFailed(let name)),
             (.generate(_, _, let path, _, _, _), LocalModelError.loadFailed(let name)):
            (model, file) = (name, path)
        default:
            return error
        }
        let opened = await BoundedFileRead.run(deadline: FolderPermission.lookDeadline) { FolderPermission.system.openError(file) }
        guard case .done(EPERM) = opened else { return error }
        return ParolaError.modelLoadFailed(model, underlying: FixedFailureText.modelFolderNotAllowed)
    }

    private func transcriber(_ owner: Int, _ engine: EngineID, _ models: URL) async throws -> any Transcriber {
        if let existing = transcribers[owner] { return existing }
        let store = stores[models] ?? ModelStore(modelsDirectory: models, publishesAddedModels: true)
        stores[models] = store
        _ = store.scan()
        let made = try await makeTranscriber(engine, store)
        if let raced = transcribers[owner] { return raced }
        transcribers[owner] = made
        return made
    }

    private func languageModelHost() throws -> LanguageModelHost {
        guard let languageModels else { throw LocalModelError.notInThisBuild }
        return languageModels
    }

    private func languageModel(_ id: String) throws -> LocalLanguageModel {
        guard let model = LocalLanguageModel.model(id: id) else { throw LocalModelError.notDownloaded(model: id) }
        return model
    }

    private func handlers(for job: Int) -> TranscribeHandlers {
        let send = send
        let report: @Sendable (HelperProgress) -> Void = { _ = send(.progress(job: job, $0)) }
        var handlers = TranscribeHandlers(
            onPartial: { report(.partial($0)) },
            onProgress: { report(.progress($0)) },
            onStage: { report(.stage($0)) },
            onPreparing: { report(.preparing($0)) },
            onWorkProfile: { report(.workProfile($0)) },
            onLines: { report(.lines($0)) }
        )
        handlers.onWindowEnergies = { report(.windowEnergies($0)) }
        return handlers
    }

    private func holdsNothing() async -> Bool {
        guard jobs.isEmpty, languageModels?.isHolding != true else { return false }
        for transcriber in transcribers.values where await transcriber.loadedModelName() != nil { return false }
        return jobs.isEmpty
    }

    private func exitOnceEmpty() async {
        guard !exiting, await holdsNothing() else { return }
        idle.arm(after: idleExit, clock: ContinuousClock()) { [weak self] epoch in
            await self?.exitIfEmpty(epoch)
        }
    }

    private func exitIfEmpty(_ epoch: Int) async {
        guard idle.isCurrent(epoch), await holdsNothing(), idle.isCurrent(epoch) else { return }
        ParolaLog.info(.models, "the helper process holds no job and no model; exiting")
        await shutdown()
    }
}

/// The helper's language model: loads, answers and frees on one thread of its own, as the runner does in the app.
/// `@unchecked Sendable`: `loaded` is read and written only on `queue`.
final class LanguageModelHost: @unchecked Sendable {
    private let engine: any LocalModelEngine
    private let queue = DispatchQueue(label: "app.parola.helper.language-model", qos: .userInitiated)
    private var loaded: (owner: Int, model: String, file: URL, session: any LocalModelSession)? {
        didSet {
            let owner = loaded?.owner
            holding.withLock { $0 = owner }
        }
    }
    /// The loaded model's owner, readable off the queue so a generation in progress never blocks it.
    private let holding = OSAllocatedUnfairLock<Int?>(initialState: nil)

    var isHolding: Bool {
        holding.withLock { $0 != nil }
    }

    init(engine: any LocalModelEngine) {
        self.engine = engine
    }

    func load(owner: Int, model: LocalLanguageModel, file: URL) async throws {
        try await onQueue { _ = try self.session(owner: owner, model: model, file: file) }
    }

    func generate(
        owner: Int,
        model: LocalLanguageModel,
        file: URL,
        prompt: LocalPrompt,
        maxTokens: Int,
        sampling: LocalLanguageModel.Sampling,
        emit: @escaping @Sendable (String) -> Void
    ) async throws {
        let stop = OSAllocatedUnfairLock(initialState: false)
        try await withTaskCancellationHandler {
            try await onQueue {
                let session = try self.session(owner: owner, model: model, file: file)
                do {
                    try session.generate(prompt, maxTokens: maxTokens, sampling: sampling, shouldStop: { stop.withLock { $0 } }, emit: emit)
                } catch let error as LocalModelError {
                    if case .generationFailed = error { self.loaded = nil }
                    throw error
                }
                if stop.withLock({ $0 }) { throw CancellationError() }
            }
        } onCancel: {
            stop.withLock { $0 = true }
        }
    }

    /// Returns at once for an owner that holds no model here: behind another's generation it would hold up every request after it.
    func release(_ owner: Int) async {
        guard holding.withLock({ $0 }) == owner else { return }
        try? await onQueue {
            if self.loaded?.owner == owner { self.loaded = nil }
        }
    }

    /// Frees the model before the process exits, since ggml's Metal teardown at exit aborts on buffers still held.
    func releaseAll() {
        queue.sync { loaded = nil }
    }

    private func session(owner: Int, model: LocalLanguageModel, file: URL) throws -> any LocalModelSession {
        if let loaded, loaded.model == model.id, loaded.file == file {
            self.loaded?.owner = owner
            return loaded.session
        }
        loaded = nil
        guard FileManager.default.fileExists(atPath: file.path) else { throw LocalModelError.notDownloaded(model: model.displayName) }
        let session = try engine.load(model, from: file)
        loaded = (owner, model.id, file, session)
        return session
    }

    private func onQueue(_ work: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}
