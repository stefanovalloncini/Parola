import Foundation
import Observation
import ParolaCore

/// The models that tell speakers apart, brought down in the download lane by whoever needs them first: a run that detects speakers,
/// a take with live text, or the voices Parola knows.
@MainActor
@Observable
final class SpeakerModelDownloads {
    /// Why a download ended without its models, in words for the person, until it is tried again or given up.
    private(set) var failures: [SpeakerModel: String] = [:]
    /// The models an earlier download left unfinished or that lost a file, as the disk was last read.
    private(set) var incomplete: [SpeakerModel: IncompleteModel] = [:]

    let lane: DownloadLane
    @ObservationIgnored let store: ModelStore
    @ObservationIgnored private var tasks: [SpeakerModel: Task<Void, any Error>] = [:]

    init(lane: DownloadLane, store: ModelStore = .shared) {
        self.lane = lane
        self.store = store
    }

    nonisolated static func title(of model: SpeakerModel, bundle: Bundle = .main) -> String {
        switch model {
        case .file: String(localized: "Speaker detection", bundle: bundle)
        case .live: String(localized: "Live speaker detection", bundle: bundle)
        }
    }

    /// The models a run waits for right now.
    var forFiles: Download? { lane.download(SpeakerModel.file.id) }

    /// The ones that ended without their models, or that need the rest of their files.
    var stopped: [SpeakerModel] {
        SpeakerModel.allCases.filter { model in
            guard tasks[model] == nil, incomplete[model]?.isComing != true else { return false }
            return failures[model] != nil || incomplete[model] != nil
        }
    }

    func refresh() {
        let store = store
        Task {
            let found = await Task.detached(priority: .utility) {
                SpeakerModel.allCases.reduce(into: [SpeakerModel: IncompleteModel]()) { $0[$1] = store.incomplete($1) }
            }.value
            if incomplete != found { incomplete = found }
        }
    }

    /// Joins a download already under way.
    @discardableResult
    func start(_ model: SpeakerModel) -> Task<Void, any Error> {
        if let running = tasks[model] { return running }
        failures[model] = nil
        let store = store
        let held = incomplete[model].map { $0.reason == .interrupted ? Double($0.heldBytes) : 0 } ?? 0
        let task = Task {
            defer {
                tasks[model] = nil
                refresh()
            }
            do {
                try await lane.run(
                    model.id, title: Self.title(of: model), bytes: model.sizeBytes, from: min(0.99, held / Double(model.sizeBytes)), beside: true
                ) { progress in
                    #if os(iOS)
                    try await ScreenAwake.during { try await store.download(model, progress: progress) }
                    #else
                    try await store.download(model, progress: progress)
                    #endif
                }
            } catch is CancellationError {
                try? await store.discardUnfinishedDownload(model)
                // The person cancelled the download and not the run that waits for it, which goes on without speakers.
                throw ParolaError.modelDownloadFailed(model.name, underlying: FixedFailureText.downloadCancelled)
            } catch {
                failures[model] = FailureText.message(for: error)
                throw error
            }
        }
        tasks[model] = task
        return task
    }

    /// Returns once the models are here. Leaving the wait doesn't stop the download. `onActivity` is called while bytes land.
    func fetch(_ model: SpeakerModel, onActivity: @escaping @Sendable () -> Void = {}) async throws {
        let store = store
        if await Task.detached(operation: { store.isInstalled(model) }).value { return }
        let task = start(model)
        let beat = Task {
            var last: Double?
            while !Task.isCancelled {
                if let fraction = lane.download(model.id)?.fraction, fraction != last {
                    last = fraction
                    onActivity()
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        defer { beat.cancel() }
        try await task.valueUnlessCancelled()
    }

    /// Goes on with what an earlier launch left under way.
    func resumeUnfinished() {
        for model in SpeakerModel.allCases where lane.unfinishedAtQuit.contains(model.id) && !store.isInstalled(model) { start(model) }
    }

    /// Deletes what has come down of a model that isn't whole.
    func delete(_ model: SpeakerModel) {
        failures[model] = nil
        let store = store
        Task {
            do {
                if store.incomplete(model) != nil { try await store.delete(model) }
            } catch {
                failures[model] = FailureText.message(for: error)
            }
            refresh()
        }
    }
}
