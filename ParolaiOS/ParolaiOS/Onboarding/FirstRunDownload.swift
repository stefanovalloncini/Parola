import Foundation
import ParolaCore

/// The model download the introduction starts on its model page, followed until the last page.
@MainActor
@Observable
final class FirstRunDownload {
    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case finished
        case failed(String)
        case declined
    }

    typealias Fetch = @MainActor (String, @escaping @Sendable (Double) -> Void) async throws -> Void

    private(set) var modelID: String?
    private(set) var phase: Phase = .idle
    @ObservationIgnored private let fetch: Fetch?
    @ObservationIgnored private let isInstalled: (String) -> Bool
    @ObservationIgnored private var ticket = 0
    @ObservationIgnored private var transfer: Task<Void, any Error>?

    init(
        fetch: Fetch? = nil,
        isInstalled: @escaping (String) -> Bool = { ModelStore.shared.isInstalled($0) }
    ) {
        self.fetch = fetch
        self.isInstalled = isInstalled
    }

    func run(_ id: String, through model: AppModel? = nil) async {
        guard !isDownloading(id) else { return }
        dropOtherTransfer(for: id)
        ticket &+= 1
        let current = ticket
        modelID = id
        guard !isInstalled(id) else {
            phase = .idle
            return
        }
        phase = .downloading(0)
        let fetch = fetch ?? { id, progress in
            guard let model else { return _ = try await ModelStore.shared.download(variant: id, progress: progress) }
            try await model.fetchModel(id, progress: progress)
        }
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in self?.advance(to: fraction, ticket: current) }
        }
        let task = Task { try await fetch(id, report) }
        transfer = task
        do {
            try await task.value
            if current == ticket { phase = .finished }
        } catch is CancellationError {
            if current == ticket { phase = .declined }
        } catch {
            if current == ticket { phase = .failed(FailureText.message(for: error)) }
        }
    }

    func decline(_ id: String) {
        guard !isDownloading(id) else { return }
        dropOtherTransfer(for: id)
        ticket &+= 1
        modelID = id
        phase = .declined
    }

    /// A model the person moved away from stops downloading; the store keeps the files it finished for a later try.
    private func dropOtherTransfer(for id: String) {
        guard modelID != id else { return }
        transfer?.cancel()
        transfer = nil
    }

    /// What the last page shows for `selected`: nothing once it is installed and no download of it ran here.
    func card(for selected: String, in lane: DownloadLane? = nil) -> DownloadCardState? {
        let state = DownloadCardState.make(selected: selected, modelID: modelID, phase: phase, isInstalled: isInstalled(selected))
        guard case .downloading = state, let coming = lane?.download(selected), coming.isHeldUp else { return state }
        return .heldUp(coming.state)
    }

    #if DEBUG
    func preview(_ phase: Phase, for id: String) {
        ticket &+= 1
        modelID = id
        self.phase = phase
    }
    #endif

    /// A second Continue or Try Again for the model already on its way waits in the store's queue and hears no progress, so the running one keeps the card.
    private func isDownloading(_ id: String) -> Bool {
        guard modelID == id, case .downloading = phase else { return false }
        return true
    }

    private func advance(to fraction: Double, ticket: Int) {
        guard ticket == self.ticket, case .downloading = phase else { return }
        phase = .downloading(fraction)
    }
}

enum DownloadCardState: Equatable {
    case downloading(Double)
    case heldUp(Download.State)
    case ready
    case failed(String)
    case later

    static func make(selected: String, modelID: String?, phase: FirstRunDownload.Phase, isInstalled: Bool) -> DownloadCardState? {
        switch modelID == selected ? phase : .idle {
        case .downloading(let fraction): .downloading(fraction)
        case .finished: .ready
        case .failed(let message): .failed(message)
        case .idle, .declined: isInstalled ? nil : .later
        }
    }
}

extension FirstRunDownload {
    /// Runs the download, then tells the app: a failure after the introduction has closed goes to the app's error banner.
    func run(_ id: String, for model: AppModel) async {
        await run(id, through: model)
        model.refreshModelList()
        if case .failed(let message) = phase, modelID == id, model.settings.onboardingComplete {
            model.lastError = message
        }
    }

    func retry(for model: AppModel) async {
        guard let id = modelID else { return }
        if await model.downloadGate.allowsDownload(of: id) {
            await run(id, for: model)
        } else {
            decline(id)
        }
    }
}
