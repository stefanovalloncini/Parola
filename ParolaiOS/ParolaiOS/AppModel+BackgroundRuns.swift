import Foundation
import ParolaCore

extension AppModel {
    func startBackgroundRuns() {
        runNotifier.install()
        runNotifier.onOpenEntry = { [weak self] id in self?.pendingOpenEntryID = id }
        backgroundRuns.start(processing: ContinuedProcessingSubmitter(), notifier: runNotifier)
        backgroundRuns.modelIsInstalled = { [settings] in ModelStore.shared.isInstalled(settings.modelName) }
        coordinator.postTakeNotice = { [backgroundRuns, runNotifier] body in
            guard !backgroundRuns.isForeground() else { return }
            runNotifier.post(RunNotification(title: "Parola", body: body, entryID: nil))
        }
    }
}
