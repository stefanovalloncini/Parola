import Foundation
import ParolaCore
import UIKit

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

    /// A recording started from a control would wait, microphone off, for a download question nobody can see.
    func refuseUnseenDownloadQuestion() async throws {
        guard !coordinator.hasTake, UIApplication.shared.applicationState == .background,
              await downloadGate.asksFirst(for: settings.takeModel()) else { return }
        let refusal = RecordingIntentError.downloadNeedsApp
        coordinator.postTakeNotice?(String(localized: refusal.localizedStringResource))
        throw refusal
    }
}
