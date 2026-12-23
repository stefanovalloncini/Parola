import Foundation

extension AppModel {
    /// The model's half of a tip's moment; the window and its sheets are read where the tip hangs.
    func tipSituation(at now: Date) -> TipSituation {
        let take = recording.flatMap { $0.isArming || $0.isCapturing ? $0 : nil }
        return TipSituation(
            showsTips: defaults.bool(.showTips),
            introductionUp: introduction.isPresented || introduction.whatsNew.owed != nil,
            dictating: dictationController.hasTakeInFlight,
            recordingElapsed: take?.elapsed(at: now)
        )
    }

    /// The feature was used, from wherever, so its tip never needs to come up; a window showing it closes it.
    func noteTipUsed(_ tip: TipID) {
        guard !TipCenter.suppressesTips(mode: mode) else { return }
        DefaultsTipStore(defaults: defaults).noteUsed(tip)
        NotificationCenter.default.post(name: .parolaTipUsed, object: tip.rawValue)
    }

    /// Settings ▸ General's Show Tips Again: each tip can come back once more, and the switch goes on.
    func showTipsAgain() {
        DefaultsTipStore(defaults: defaults).showAgain()
        defaults.set(true, for: .showTips)
    }
}
