import Foundation

/// A newer feature's one-time pointer, named after the control it hangs off.
enum TipID: String, CaseIterable, Sendable {
    case muteMicrophone
    case markerLabels
    case takeMicrophone
    case copyTime
    case libraryGrid
    case speakerBand
}

/// What a person has had of the tips across launches: the ones seen or no longer needed, when the last came up, and the first day.
struct TipLedger: Equatable, Sendable {
    var seen: Set<TipID> = []
    var lastShown: Date?
    var firstDay: Date?

    mutating func noteShown(_ tip: TipID, at now: Date) {
        seen.insert(tip)
        lastShown = now
    }

    /// Show Tips Again: every tip can come back, one a day as before; the first day stays the first day.
    mutating func showAgain() {
        seen = []
        lastShown = nil
    }
}

/// The app around a tip at the moment it would come up.
struct TipSituation: Equatable, Sendable {
    var showsTips = true
    var windowActive = true
    var introductionUp = false
    var sheetUp = false
    var dictating = false
    /// How long the running recording has captured; nil while none runs.
    var recordingElapsed: TimeInterval?
}

/// Whether a tip comes up now, and if not, when it could.
enum TipVerdict: Equatable, Sendable {
    case show
    /// Seen already, or this launch shows no tips.
    case never
    /// Held by something with no known end; the window's next visit asks again.
    case notNow
    /// Held by a recording's first seconds, for this long.
    case after(TimeInterval)
}

/// When a tip may come up: once each, one per window visit, one a day, none on the first day, none over the introduction, a sheet, a dictation or a recording's first seconds.
struct TipRules: Sendable {
    static let recordingQuiet: TimeInterval = 10

    var calendar: Calendar = .current

    func verdict(
        for tip: TipID, ledger: TipLedger, situation: TipSituation, now: Date, visitHadTip: Bool, suppressed: Bool
    ) -> TipVerdict {
        if suppressed || ledger.seen.contains(tip) { return .never }
        guard situation.showsTips, situation.windowActive, !visitHadTip else { return .notNow }
        guard let firstDay = ledger.firstDay, !calendar.isDate(firstDay, inSameDayAs: now) else { return .notNow }
        if let last = ledger.lastShown, calendar.isDate(last, inSameDayAs: now) { return .notNow }
        if situation.introductionUp || situation.sheetUp || situation.dictating { return .notNow }
        if let elapsed = situation.recordingElapsed, elapsed < Self.recordingQuiet {
            return .after(Self.recordingQuiet - elapsed)
        }
        return .show
    }
}
