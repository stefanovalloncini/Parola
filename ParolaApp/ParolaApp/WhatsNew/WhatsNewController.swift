import Foundation
import ParolaCore

/// What an update brought, told once: the page this launch owes, the one on screen, and the version last told.
@MainActor
@Observable
final class WhatsNewController {
    /// Kept out of the settings table: a backup restored on another Mac says nothing about what was read there.
    static let toldKey = "whatsNewTold"

    /// The page on screen; closing it in any way clears it.
    var page: WhatsNewPage?

    /// What Help ▸ What's New in Parola opens: the running version's page, or the last one before it.
    let latest: WhatsNewPage?

    /// The page an update brought and nobody has seen yet.
    @ObservationIgnored private(set) var owed: WhatsNewPage?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let version: String

    /// `usedBefore` tells an update from a version that kept no record from a first install; a suppressed launch owes nothing and writes nothing.
    init(
        defaults: UserDefaults,
        version: String = Parola.version,
        pages: [WhatsNewPage] = WhatsNewNotes.pages,
        features: FeatureSet,
        usedBefore: Bool,
        suppressed: Bool
    ) {
        self.defaults = defaults
        self.version = version
        let kept = pages.compactMap { $0.kept(for: features) }.sorted { Self.isOlder($0.version, than: $1.version) }
        let reached = kept.last { !Self.isOlder(version, than: $0.version) }
        // A build made before the version is cut already has the next one's lines.
        latest = reached ?? kept.last
        guard !suppressed else { return }
        let told = defaults.string(forKey: Self.toldKey)
        if let reached, told.map({ Self.isOlder($0, than: reached.version) }) ?? usedBefore {
            owed = reached
        } else {
            noteTold()
        }
    }

    /// By number, part by part, so 1.10.0 comes after 1.9.0.
    nonisolated static func isOlder(_ version: String, than other: String) -> Bool {
        version.compare(other, options: .numeric) == .orderedAscending
    }

    /// The update's page, once: from here on it counts as told, however it is closed.
    func showOwed() {
        guard let owed else { return }
        self.owed = nil
        noteTold()
        page = owed
    }

    /// Help's way in, at any time; it settles what an update still owed.
    func show() {
        if owed != nil {
            owed = nil
            noteTold()
        }
        page = latest
    }

    func close() {
        page = nil
    }

    /// Never goes back, so an older version run in between tells nothing twice.
    private func noteTold() {
        if let told = defaults.string(forKey: Self.toldKey), !Self.isOlder(told, than: version) { return }
        defaults.set(version, forKey: Self.toldKey)
    }
}
