import Foundation

extension AppModel {
    func startBackgroundRuns() {
        runNotifier.install()
        runNotifier.onOpenEntry = { [weak self] id in self?.pendingOpenEntryID = id }
        backgroundRuns.start(processing: ContinuedProcessingSubmitter(), notifier: runNotifier)
    }
}
