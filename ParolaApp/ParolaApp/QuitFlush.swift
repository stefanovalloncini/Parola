import Foundation
import os
import ParolaCore

/// The writes a quit still owes the disk, taken from the model on the main actor; no step hops back to it, since the terminate fallback runs them with the main thread blocked.
struct QuitFlush: Sendable {
    enum Step: String, LogSafe {
        case transcriptSave, keptAudio, library, watchedFolderBaselines, diagnostics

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
                        pending.transcript, for: pending.id, favorites: pending.favorites, notes: pending.notes,
                        expectingContent: pending.content
                    )
                }))
            }
            if let keeping = model.audioRemoval.keepWrites {
                steps.append((.keptAudio, { _ = await keeping.result }))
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

    /// For a wait that ran out of time, or a backstop that answered first: names the step still running and the ones behind it, if the flush had not finished after all.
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

/// One answer per quit, from its own work or from its backstop, whichever comes first.
@MainActor
final class PendingQuit {
    enum Phase: String, LogSafe {
        case savingTakes, discardingTake, finishingDictation, flushing

        var logToken: String { rawValue }
    }

    var phase: Phase
    private var reply: (@MainActor (Bool) -> Void)?

    init(phase: Phase, reply: @escaping @MainActor (Bool) -> Void) {
        self.phase = phase
        self.reply = reply
    }

    var isAnswered: Bool { reply == nil }

    /// False when the quit had already been answered.
    @discardableResult
    func answer(_ quits: Bool) -> Bool {
        guard let reply else { return false }
        self.reply = nil
        reply(quits)
        return true
    }
}

/// A quit's last resort when its own limits did not end it, as a Swift pool with every thread parked would not, or when AppKit's wait for the answer can't drain the main queue: a timer on the main run loop.
struct QuitBackstop {
    let arm: @MainActor (Duration, @escaping @MainActor @Sendable () -> Void) -> Void

    /// The main run loop's, except in the unit-test host, where a quit a test asks for without a probe arms nothing.
    static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> QuitBackstop? {
        TestHostSandbox.isTestHost(environment) ? nil : .mainRunLoop
    }

    static var mainRunLoop: QuitBackstop {
        QuitBackstop { delay, fire in _ = timer(after: delay, fire) }
    }

    /// In the common modes, which take in the modal-panel loop AppKit waits in for the quit's answer.
    static func timer(after delay: Duration, _ fire: @escaping @MainActor @Sendable () -> Void) -> Timer {
        let timer = Timer(timeInterval: delay / .seconds(1), repeats: false) { _ in
            MainActor.assumeIsolated { fire() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
