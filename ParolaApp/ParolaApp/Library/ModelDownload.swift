import Foundation
import Observation
import ParolaCore

/// The model download running beside the app: its bar, whether the model takes over once it is here, and the one Parola suggests.
@MainActor
@Observable
final class ModelDownload {
    struct Running: Equatable {
        let id: String
        var fraction: Double
        /// The model in use when the download started, which it takes over from; nil for one fetched to have at hand.
        let replaces: String?
    }

    /// The recommended model Parola suggests on Home; nil where there is none to download.
    let offeredID: String?
    private(set) var offerDeclined: Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var task: Task<Void, Never>?
    private(set) var running: Running?
    /// The last model that arrived, until its card goes.
    private(set) var arrivedID: String?

    init(defaults: UserDefaults, offeredID: String?) {
        self.defaults = defaults
        self.offeredID = offeredID
        offerDeclined = defaults.bool(.modelOfferDeclined)
    }

    /// The catalog's recommended model beside Apple Speech, which is recommended for its own engine.
    static func offer(managed: ManagedConfiguration, catalog: [ModelVariant] = ModelCatalog.all) -> String? {
        guard !managed.disableModelDownloads else { return nil }
        let allowed = managed.filterAllowed(catalog)
        guard allowed.contains(where: { $0.engineID == .appleSpeech }) else { return nil }
        return allowed.first { $0.category == .recommended && $0.engineID != .appleSpeech }?.id
    }

    /// The model to suggest: only to someone who still writes with Apple Speech and has downloaded nothing.
    func offer(selected: String, downloaded: [String]) -> String? {
        guard let offeredID, !offerDeclined, running == nil, downloaded.isEmpty,
              ModelCatalog.variant(id: selected)?.engineID == .appleSpeech
        else { return nil }
        return offeredID
    }

    func declineOffer() {
        setOfferDeclined(true)
    }

    func setOfferDeclined(_ declined: Bool) {
        offerDeclined = declined
        defaults.set(declined, for: .modelOfferDeclined)
    }

    func began(_ id: String, replacing current: String?) {
        running = Running(id: id, fraction: 0, replaces: current)
        arrivedID = nil
    }

    func progressed(_ id: String, to fraction: Double) {
        guard running?.id == id else { return }
        running?.fraction = fraction
    }

    /// The model to use from now on, when nothing else was picked since the download started.
    func arrived(_ id: String, selected: String) -> String? {
        guard let running, running.id == id else { return nil }
        self.running = nil
        arrivedID = id
        return running.replaces == selected ? id : nil
    }

    func stopped() {
        running = nil
    }

    func forgetArrival() {
        arrivedID = nil
    }
}
