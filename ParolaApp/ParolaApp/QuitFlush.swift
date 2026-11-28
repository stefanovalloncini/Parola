import Foundation
import os
import ParolaCore

/// The writes a quit still owes the disk, taken from the model on the main actor; no step hops back to it, since the terminate fallback runs them with the main thread blocked.
struct QuitFlush: Sendable {
    enum Step: String, LogSafe {
        case transcriptSave, library, watchedFolderBaselines, diagnostics

        var logToken: String { rawValue }
    }

    private let steps: [(Step, @Sendable () async -> Void)]
    private let reached = OSAllocatedUnfairLock<Int?>(initialState: nil)

    init(steps: [(Step, @Sendable () async -> Void)]) {
        self.steps = steps
    }

    @MainActor
    init(model: AppModel?, flushDiagnostics: (@Sendable () async -> Void)?) {
        var steps: [(Step, @Sendable () async -> Void)] = []
        if let model {
            let library = model.library
            if let pending = model.cancelAndDrainPendingTranscriptSave() {
                steps.append((.transcriptSave, {
                    try? await library.updateTranscript(
                        pending.transcript, for: pending.id, favorites: pending.favorites, notes: pending.notes
                    )
                }))
            }
            steps.append((.library, { await library.flush() }))
            if let flushBaselines = model.watchedFolderBaselineFlush() {
                steps.append((.watchedFolderBaselines, flushBaselines))
            }
        }
        if let flushDiagnostics { steps.append((.diagnostics, flushDiagnostics)) }
        self.init(steps: steps)
    }

    func run() async {
        for (index, step) in steps.enumerated() {
            reached.withLock { $0 = index }
            await step.1()
        }
        reached.withLock { $0 = nil }
    }

    /// For a wait that ran out of time: names the step still running and the ones behind it, if the flush had not finished after all.
    func reportUnfinished() {
        guard let index = reached.withLock({ $0 }) else { return }
        let step = steps[index].0
        let behind = StepList(steps: steps[(index + 1)...].map { $0.0 })
        if behind.steps.isEmpty {
            ParolaLog.error(.appLifecycle, "the quit's flush ran out of time with \(step) unfinished")
        } else {
            ParolaLog.error(.appLifecycle, "the quit's flush ran out of time with \(step) unfinished and \(behind) not reached")
        }
    }

    private struct StepList: LogSafe {
        let steps: [Step]

        var logToken: String { steps.map(\.rawValue).joined(separator: ", ") }
    }
}
