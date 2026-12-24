import Foundation
import ParolaCore
import UIKit

extension AppModel {
    func startBackgroundRuns() {
        runNotifier.install()
        runNotifier.onOpenEntry = { [weak self] id in self?.pendingOpenEntryID = id }
        backgroundRuns.start(processing: ContinuedProcessingSubmitter(), notifier: runNotifier)
        backgroundRuns.modelIsInstalled = { [settings] in ModelStore.shared.isInstalled(settings.modelName) }
        backgroundRuns.timeNoteFor = { [settings] in ReadingSpeed.note(for: $0, model: settings.modelName) }
        // Asked once a take is safe, so the question never sits over a recording; without it the notices below reach nobody.
        coordinator.onTakeSaved = { [backgroundRuns, runNotifier] in
            #if DEBUG
            guard !UITestHarness.isActive else { return }
            #endif
            guard backgroundRuns.isForeground() else { return }
            Task { await runNotifier.requestAuthorizationIfNeeded() }
        }
        coordinator.postTakeNotice = { [backgroundRuns, runNotifier] body in
            guard !backgroundRuns.isForeground() else { return }
            runNotifier.post(RunNotification(title: "Parola", body: body, entryID: nil))
        }
        coordinator.setPauseNotice = { [runNotifier] in runNotifier.setPauseNotice($0) }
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
