import Foundation
import Observation
import ParolaCore

/// The speech models coming down: which one takes over once it is here, why one stopped, what an earlier try or a damaged
/// folder left on disk, and the one Parola suggests.
@MainActor
@Observable
final class ModelDownload {
    let lane: DownloadLane
    let speakers: SpeakerModelDownloads
    /// The model Parola suggests for this Mac; nil where there is none to download.
    private(set) var offeredID: String?
    private(set) var offerDeclined: Bool
    /// The last model that arrived, until its card goes.
    private(set) var arrivedID: String?
    /// Why a download ended without its model, in words for the person, until it is tried again or dismissed.
    private(set) var failures: [String: String] = [:]
    /// The models with files on disk that can't run as they are, as the last scan found them.
    private(set) var incomplete: [String: IncompleteModel] = [:]
    /// The models folder is on a disk that isn't connected.
    private(set) var folderIsAway = false
    /// Each model that takes over once it is here, with the one in use when it was picked.
    @ObservationIgnored private var takesOverFrom: [String: String]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    private static let takesOverKey = "downloadsTakingOver"

    init(defaults: UserDefaults, offeredID: String?, lane: DownloadLane? = nil) {
        self.defaults = defaults
        self.offeredID = offeredID
        let lane = lane ?? DownloadLane(defaults: defaults)
        self.lane = lane
        speakers = SpeakerModelDownloads(lane: lane)
        offerDeclined = defaults.bool(.modelOfferDeclined)
        takesOverFrom = defaults.dictionary(forKey: Self.takesOverKey) as? [String: String] ?? [:]
    }

    // MARK: - The suggestion

    /// The model to suggest beside Apple Speech, for a Mac with `memory` bytes and someone who records `languages`.
    static func offer(
        managed: ManagedConfiguration, memory: UInt64 = .max, languages: [String] = [], catalog: [ModelVariant] = ModelCatalog.all
    ) -> String? {
        guard !managed.disableModelDownloads else { return nil }
        let allowed = managed.filterAllowed(catalog)
        guard allowed.contains(where: { $0.engineID == .appleSpeech }) else { return nil }
        return ModelCatalog.suggestion(among: allowed, memory: memory, languages: languages)?.id
    }

    /// The model to suggest on Home: only to someone who still writes with Apple Speech and has downloaded nothing.
    func offer(selected: String, downloaded: [String]) -> String? {
        guard let offeredID, !offerDeclined, lane.download(offeredID) == nil, failures[offeredID] == nil, downloaded.isEmpty,
              ModelCatalog.variant(id: selected)?.engineID == .appleSpeech
        else { return nil }
        return offeredID
    }

    func suggest(_ id: String?) {
        if offeredID != id { offeredID = id }
    }

    func declineOffer() {
        setOfferDeclined(true)
    }

    func setOfferDeclined(_ declined: Bool) {
        offerDeclined = declined
        defaults.set(declined, for: .modelOfferDeclined)
    }

    // MARK: - What the disk holds

    func read(_ scan: ModelScan) {
        if incomplete != scan.incomplete { incomplete = scan.incomplete }
        if folderIsAway != scan.folderIsAway { folderIsAway = scan.folderIsAway }
        lane.letThrough(Set(scan.installed.map(\.name)))
    }

    /// The model was whole on this Mac and only needs some files again, so nobody chose to be without it.
    func needsRepair(_ id: String) -> Bool {
        incomplete[id].map { $0.reason != .interrupted } ?? false
    }

    /// A scan that doesn't find `id` is no reason to choose another: its disk is away, or it only needs repair.
    func isExpected(_ id: String) -> Bool {
        folderIsAway || needsRepair(id)
    }

    /// A model that isn't on this Mac now but may be again without anyone picking it: its disk is away, it needs repair, or its download runs or was cut off by the last quit.
    func mayComeBack(_ id: String) -> Bool {
        isExpected(id) || isComing(id) || incomplete[id]?.isComing == true || lane.unfinishedAtQuit.contains(id)
    }

    // MARK: - Downloads

    /// The models on their way or waiting, in line order.
    var coming: [Download] {
        lane.downloads.filter { ModelCatalog.shippedVariant(id: $0.id) != nil }
    }

    /// False when the model is in line already. With `current`, the model takes its place once it is here, unless another was picked meanwhile.
    @discardableResult
    func start(
        _ id: String, replacing current: String?, work: @escaping DownloadLane.Work,
        ended: @escaping @MainActor (Result<Void, any Error>) -> Void
    ) -> Bool {
        if let current, current != id { setTakesOver(id, from: current) }
        guard tasks[id] == nil else { return false }
        failures[id] = nil
        arrivedID = nil
        let variant = ModelCatalog.shippedVariant(id: id)
        let bytes = variant?.sizeBytes ?? 0
        let held = Double(incomplete[id]?.heldBytes ?? 0)
        let start = bytes > 0 && !needsRepair(id) ? min(0.99, held / Double(bytes)) : 0
        tasks[id] = Task {
            let result: Result<Void, any Error>
            do {
                try await lane.run(id, title: variant?.displayName ?? id, bytes: bytes, from: start, work: work)
                result = .success(())
            } catch {
                result = .failure(error)
            }
            tasks[id] = nil
            ended(result)
        }
        return true
    }

    /// The downloads that ended without their model, or that an earlier launch left unfinished, in the catalog's order.
    var stoppedIDs: [String] {
        ModelCatalog.all.map(\.id).filter { id in
            guard lane.download(id) == nil, incomplete[id]?.isComing != true, !needsRepair(id) || failures[id] != nil else { return false }
            return failures[id] != nil || incomplete[id] != nil
        }
    }

    /// Whether the model is on its way or in line.
    func isComing(_ id: String) -> Bool {
        tasks[id] != nil
    }

    func cancel(_ id: String) {
        tasks[id]?.cancel()
    }

    func settled(_ id: String) async {
        await tasks[id]?.value
    }

    /// The model to use from now on, when nothing else was picked since the download started.
    func arrived(_ id: String, selected: String) -> String? {
        arrivedID = id
        failures[id] = nil
        let replaced = takesOverFrom[id]
        setTakesOver(id, from: nil)
        return replaced == selected ? id : nil
    }

    func stopped(_ id: String, saying message: String? = nil) {
        failures[id] = message
        if message == nil { setTakesOver(id, from: nil) }
    }

    func forgetFailure(of id: String) {
        stopped(id)
    }

    func forgetArrival() {
        arrivedID = nil
    }

    private func setTakesOver(_ id: String, from current: String?) {
        guard takesOverFrom[id] != current else { return }
        takesOverFrom[id] = current
        defaults.set(takesOverFrom, forKey: Self.takesOverKey)
    }

    func takesOver(_ id: String) -> Bool {
        takesOverFrom[id] != nil
    }
}

extension DownloadLane {
    /// A test and a sandbox download from stand-ins, so what the Mac is connected to doesn't hold them up.
    static func forLaunch(_ bootstrap: AppBootstrap, defaults: UserDefaults) -> DownloadLane {
        guard bootstrap.mode == .test || bootstrap.sideEffects.isEmpty else { return DownloadLane(defaults: defaults) }
        return DownloadLane(defaults: defaults, lines: { AsyncStream { $0.yield(.open) } })
    }
}
