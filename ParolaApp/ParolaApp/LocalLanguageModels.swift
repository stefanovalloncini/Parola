import Foundation
import ParolaCore
import ParolaLlama

/// The language models Parola downloads and runs on this Mac: their downloads, and the one runner that loads a model
/// when a task first asks it and lets it go when idle.
@MainActor
@Observable
final class LocalLanguageModels {
    enum Download: Equatable {
        case running(progress: Double)
        case failed(String)
    }

    private(set) var installed: Set<String>
    private(set) var downloads: [String: Download] = [:]
    private(set) var deleting: Set<String> = []
    private(set) var activity = LocalModelRunner.Activity()

    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let store: ModelStore
    @ObservationIgnored private let runner: LocalModelRunner
    @ObservationIgnored private let residency: ModelResidencyCoordinator
    @ObservationIgnored private let memory: UInt64

    init(store: ModelStore, engine: any LocalModelEngine, residency: ModelResidencyCoordinator, memory: UInt64) {
        self.store = store
        self.runner = LocalModelRunner(engine: engine)
        self.residency = residency
        self.memory = memory
        self.installed = Set(LocalLanguageModel.all.filter { store.isInstalled($0) }.map(\.id))
        runner.reportActivity { [weak self] activity in
            Task { @MainActor [weak self] in self?.show(activity) }
        }
    }

    /// With `helper`, the model loads and answers in the helper process, and the runner lets go of it when that process ends.
    static func make(store: ModelStore, residency: ModelResidencyCoordinator, memory: UInt64, helper: EngineHelperLink?) -> LocalLanguageModels {
        guard let helper else {
            return LocalLanguageModels(store: store, engine: LlamaEngine(), residency: residency, memory: memory)
        }
        let models = LocalLanguageModels(
            store: store, engine: HelperModelEngine(link: helper, local: LlamaEngine()), residency: residency, memory: memory
        )
        let runner = models.runner
        helper.onHelperEnded { Task { await runner.unload() } }
        return models
    }

    /// The models this Mac has the memory for, and any it already holds.
    var listed: [LocalLanguageModel] {
        LocalLanguageModel.all.filter { $0.runs(withMemory: memory) || installed.contains($0.id) }
    }

    var installedModels: [LocalLanguageModel] {
        LocalLanguageModel.all.filter { installed.contains($0.id) }
    }

    func isInstalled(_ id: String) -> Bool {
        installed.contains(id)
    }

    /// Whether the model is in memory now, so a call on it starts without a load.
    func isLoaded(_ id: String) -> Bool {
        LocalLanguageModel.model(id: id).map(runner.isLoaded) ?? false
    }

    /// Whether a call on `choice` would wait behind another task's generation.
    func isBusy(for choice: LanguageModelProviderChoice) -> Bool {
        guard case .localModel = choice else { return false }
        return activity.running && activity.waiting > 0
    }

    /// For a quit: stops a generation in flight and frees the model before the process exits, since ggml's Metal
    /// teardown at exit aborts on buffers still held. Blocks the main thread for a few seconds at most.
    func terminate() {
        runner.terminate()
        let now = runner.activity
        guard now.loaded != nil || now.running || now.waiting > 0 else { return }
        let runner = runner
        let freed = DispatchSemaphore(value: 0)
        Task.detached {
            await runner.unload()
            freed.signal()
        }
        if freed.wait(timeout: .now() + 3) == .timedOut {
            ParolaLog.error(.ai, "the local language model was still running when Parola quit")
        }
    }

    private func show(_ next: LocalModelRunner.Activity) {
        guard next.serial > activity.serial else { return }
        activity = next
    }

    // MARK: - Download

    @discardableResult
    func download(_ model: LocalLanguageModel) -> Task<Void, Never>? {
        guard tasks[model.id] == nil, !installed.contains(model.id), !deleting.contains(model.id) else { return nil }
        downloads[model.id] = .running(progress: 0)
        let store = store
        let progress = progressHandler(for: model.id)
        let task = Task { [weak self] in
            let failure: String?
            do {
                try await store.download(model, progress: progress)
                failure = nil
            } catch is CancellationError {
                failure = nil
            } catch {
                failure = FailureText.message(for: error)
            }
            self?.finish(model, failure: failure)
        }
        tasks[model.id] = task
        return task
    }

    func cancelDownload(_ model: LocalLanguageModel) {
        tasks[model.id]?.cancel()
    }

    /// Stops a generation in flight, then frees the model and removes its file before anything can load it again.
    @discardableResult
    func delete(_ model: LocalLanguageModel) -> Task<Void, Never>? {
        guard !deleting.contains(model.id) else { return nil }
        deleting.insert(model.id)
        installed.remove(model.id)
        runner.interrupt()
        let runner = runner
        let store = store
        return Task { [weak self] in
            let failure: String?
            do {
                try await runner.unload { try store.delete(model) }
                failure = nil
            } catch {
                failure = FailureText.message(for: error)
            }
            self?.deleting.remove(model.id)
            self?.finish(model, failure: failure)
        }
    }

    private func progressHandler(for id: String) -> @Sendable (Double) -> Void {
        { [weak self] fraction in
            Task { @MainActor [weak self] in self?.advance(id, to: fraction) }
        }
    }

    private func advance(_ id: String, to fraction: Double) {
        guard case .running(let progress)? = downloads[id] else { return }
        downloads[id] = .running(progress: max(progress, min(1, fraction)))
    }

    private func finish(_ model: LocalLanguageModel, failure: String?) {
        tasks[model.id] = nil
        downloads[model.id] = failure.map(Download.failed)
        if store.isInstalled(model) {
            installed.insert(model.id)
        } else {
            installed.remove(model.id)
        }
    }

    // MARK: - Answering

    /// The model `id` names, answering with `instructions`; it throws when the model isn't downloaded.
    func languageModel(id: String, instructions: String) throws -> any LanguageModel {
        guard let model = LocalLanguageModel.model(id: id), installed.contains(id) else {
            throw LocalModelError.notDownloaded(model: LocalLanguageModel.model(id: id)?.displayName ?? id)
        }
        let residency = residency
        let memory = memory
        return LocalChatModel(
            model: model,
            file: store.languageModelFile(for: model),
            instructions: instructions,
            runner: runner,
            waitForRoom: { try await Self.waitForRoom(for: model, residency: residency, memory: memory) }
        )
    }

    /// Loads the model ahead of the call that will need it, when it fits in memory beside `speechModels`.
    func prepare(id: String, beside speechModels: [String]) async {
        guard let model = LocalLanguageModel.model(id: id), installed.contains(id),
              isLoaded(id) || Self.hasRoomAhead(for: model.minimumMemoryBytes, beside: speechModels, memory: memory) else { return }
        await runner.prepare(model, file: store.languageModelFile(for: model))
    }

    /// Waits as a first load of `choice` would, for a caller whose own time limit starts afterwards.
    func waitForRoom(toLoad choice: LanguageModelProviderChoice) async {
        guard case .localModel(let id) = choice, !isLoaded(id), let model = LocalLanguageModel.model(id: id) else { return }
        try? await Self.waitForRoom(for: model, residency: residency, memory: memory)
    }

    /// Holds a first load back while a file run keeps a speech model loaded that leaves no room for this one.
    nonisolated static func waitForRoom(for model: LocalLanguageModel, residency: ModelResidencyCoordinator, memory: UInt64) async throws {
        var logged = false
        while !fits(model, beside: await residency.speechModelsInUse(), memory: memory) {
            if !logged {
                ParolaLog.notice(.ai, "local language model waits for the speech model's run to end")
                logged = true
            }
            try await Task.sleep(for: .seconds(2))
        }
    }

    /// The memory each model asks for, added up, as the model lists decide whether a Mac can run one.
    nonisolated static func fits(_ model: LocalLanguageModel, beside speechModels: [String], memory: UInt64) -> Bool {
        let speech = speechModels.compactMap { ModelCatalog.variant(id: $0)?.minimumMemoryBytes }.reduce(0, +)
        return memory >= UInt64(model.minimumMemoryBytes + speech)
    }

    /// The same for a load no task waits for yet, where a speech model that names no minimum counts by its size.
    nonisolated static func hasRoomAhead(for bytes: Int64, beside speechModels: [String], memory: UInt64) -> Bool {
        let speech = speechModels.compactMap { ModelCatalog.variant(id: $0) }.reduce(0) { $0 + ($1.minimumMemoryBytes ?? $1.sizeBytes) }
        return memory >= UInt64(bytes + speech)
    }
}
