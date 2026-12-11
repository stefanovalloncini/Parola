import AppKit
import Foundation

/// Where the tip ledger is kept between launches.
@MainActor
protocol TipStore {
    func load() -> TipLedger
    func save(_ ledger: TipLedger)
}

extension TipStore {
    /// The feature was used, so its tip has nothing left to say; true when that is news.
    @discardableResult
    func noteUsed(_ tip: TipID) -> Bool {
        var ledger = load()
        guard ledger.seen.insert(tip).inserted else { return false }
        save(ledger)
        return true
    }

    func showAgain() {
        var ledger = load()
        ledger.showAgain()
        save(ledger)
    }
}

/// The ledger in the app's own defaults, under one key that no backup carries.
struct DefaultsTipStore: TipStore {
    static let key = "tips"

    let defaults: UserDefaults

    func load() -> TipLedger {
        let stored = defaults.dictionary(forKey: Self.key) ?? [:]
        let seen = (stored["seen"] as? [String] ?? []).compactMap(TipID.init(rawValue:))
        return TipLedger(seen: Set(seen), lastShown: stored["lastShown"] as? Date, firstDay: stored["firstDay"] as? Date)
    }

    func save(_ ledger: TipLedger) {
        var stored: [String: Any] = ["seen": ledger.seen.map(\.rawValue).sorted()]
        stored["lastShown"] = ledger.lastShown
        stored["firstDay"] = ledger.firstDay
        defaults.set(stored, forKey: Self.key)
    }
}

extension Notification.Name {
    /// Posted with the tip's raw value when its feature is used, from a menu, a key or another window.
    static let parolaTipUsed = Notification.Name("app.parola.tipUsed")
}

/// One window's tips: the one on screen, the visit the window is on, and the rules and ledger behind them.
@MainActor
@Observable
final class TipCenter {
    nonisolated static let showsTipsArgument = "--show-tips"

    private(set) var current: TipID?
    /// Goes up each time the window comes back to the front, so its anchors ask again.
    private(set) var visit = 0

    @ObservationIgnored let isSuppressed: Bool
    @ObservationIgnored private let store: any TipStore
    @ObservationIgnored private let rules: TipRules
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let situation: @MainActor (Date) -> TipSituation
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var tippedVisit: Int?
    @ObservationIgnored private var onScreen: TipID?
    @ObservationIgnored private let appearanceGrace: Duration

    init(
        store: any TipStore,
        suppressed: Bool,
        rules: TipRules = TipRules(),
        now: @escaping @MainActor () -> Date = { Date() },
        appearanceGrace: Duration = .seconds(2),
        situation: @escaping @MainActor (Date) -> TipSituation
    ) {
        self.store = store
        self.isSuppressed = suppressed
        self.rules = rules
        self.now = now
        self.situation = situation
        self.appearanceGrace = appearanceGrace
        guard !suppressed else { return }
        var ledger = store.load()
        guard ledger.firstDay == nil else { return }
        ledger.firstDay = now()
        store.save(ledger)
    }

    /// A unit-test host never shows a tip, nor does a test-mode launch unless it asks with `--show-tips`.
    nonisolated static func suppressesTips(
        mode: AppBootstrap.Mode,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = CommandLine.arguments
    ) -> Bool {
        TestHostSandbox.isTestHost(environment) || (mode == .test && !arguments.contains(showsTipsArgument))
    }

    /// The window came to the front or went behind another; each return to the front is a new visit.
    func windowActive(_ active: Bool) {
        if active, !isActive { visit += 1 }
        isActive = active
    }

    /// Asks for the tip's popover when the rules allow it; the ledger waits for `shown`.
    @discardableResult
    func offer(_ tip: TipID) -> TipVerdict {
        let moment = now()
        let ledger = store.load()
        var around = situation(moment)
        around.windowActive = around.windowActive && isActive
        let verdict = rules.verdict(
            for: tip, ledger: ledger, situation: around, now: moment,
            visitHadTip: tippedVisit == visit || current != nil, suppressed: isSuppressed
        )
        guard verdict == .show else { return verdict }
        tippedVisit = visit
        current = tip
        return .show
    }

    /// The tip's popover window is on screen with a real frame: only now does it count as seen and use the day's tip.
    func shown(_ tip: TipID) {
        guard current == tip, onScreen != tip else { return }
        var ledger = store.load()
        ledger.noteShown(tip, at: now())
        store.save(ledger)
        onScreen = tip
    }

    /// Takes back a tip whose popover is still waiting to reach the screen, so it can be asked for again; true when it did.
    @discardableResult
    func withdrawUnseen(_ tip: TipID) -> Bool {
        guard current == tip, onScreen != tip else { return false }
        current = nil
        tippedVisit = nil
        return true
    }

    /// Offers the tip until its popover is up or it has to wait for the next visit; a recording's first seconds are waited out.
    func watch(_ tip: TipID) async {
        var attempts = 0
        while !Task.isCancelled {
            switch offer(tip) {
            case .show:
                try? await Task.sleep(for: appearanceGrace)
                withdrawUnseen(tip)
                attempts += 1
                guard !Task.isCancelled, !store.load().seen.contains(tip), attempts < Self.maxAttempts else { return }
            case .after(let wait):
                try? await Task.sleep(for: Duration.seconds(wait) + Self.stagger(tip))
            case .never, .notNow:
                return
            }
        }
    }

    nonisolated static let maxAttempts = 3

    /// Tips held by the same wait come up in their order, so a recording's three never race.
    nonisolated static func stagger(_ tip: TipID) -> Duration {
        .milliseconds(250 * (TipID.allCases.firstIndex(of: tip) ?? 0))
    }

    /// A tip closed before its popover reached the screen was never seen: the visit can ask for it again.
    func close(_ tip: TipID) {
        guard current == tip else { return }
        if onScreen == tip { onScreen = nil } else { tippedVisit = nil }
        current = nil
    }

    func noteUsed(_ tip: TipID) {
        guard !isSuppressed else { return }
        store.noteUsed(tip)
        close(tip)
    }
}

extension TipCenter {
    /// The window's tips as the app runs them: its model's defaults and moment, and the sheets AppKit has up.
    static func live(for model: AppModel) -> TipCenter {
        TipCenter(
            store: DefaultsTipStore(defaults: model.defaults),
            suppressed: suppressesTips(mode: model.mode),
            situation: { [weak model] now in
                guard var situation = model?.tipSituation(at: now) else { return TipSituation(showsTips: false) }
                situation.sheetUp = NSApp.modalWindow != nil || NSApp.windows.contains { $0.attachedSheet != nil }
                return situation
            }
        )
    }
}
