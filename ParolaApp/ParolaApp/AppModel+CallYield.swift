import Foundation
import ParolaCore

extension AppModel {
    /// Every launch shows a slowed run; only one with `listens` reads Core Audio for the call that slows it.
    func beginCallYield(listens: Bool) {
        if listens, callYieldWatcher == nil { callYieldWatcher = CallYieldWatcher(yield: callYield) }
        callYield.observe { [weak self] in
            Task { @MainActor [weak self] in self?.callYieldChanged() }
        }
        callYieldChanged()
    }

    func callYieldChanged() {
        let state = callYield.current
        callYieldWatcher?.runsChanged(decoding: state.runs > 0)
        // A watcher that stops listening ends the call, so the state is read again.
        let slowed = callYield.current.slowsRuns
        if runsSlowedForCall != slowed { runsSlowedForCall = slowed }
        if !callYield.current.callActive { pumpTakesAfterRecording() }
    }
}
