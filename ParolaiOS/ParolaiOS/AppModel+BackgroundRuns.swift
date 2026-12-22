import Foundation

extension AppModel {
    func startBackgroundRuns() {
        runNotifier.install()
        runNotifier.onOpenEntry = { [weak self] id in self?.pendingOpenEntryID = id }
        backgroundRuns.start(processing: ContinuedProcessingSubmitter(), notifier: runNotifier)
        coordinator.postTakeNotice = { [backgroundRuns, runNotifier] body in
            guard !backgroundRuns.isForeground() else { return }
            runNotifier.post(RunNotification(title: "Parola", body: body, entryID: nil))
        }
    }
}
