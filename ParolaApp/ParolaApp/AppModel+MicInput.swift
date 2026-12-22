import Foundation
import ParolaCore

extension AppModel {
    /// What a take's microphone calls when it brought itself back on another input or after a stall.
    func micInputHandler(take takeID: Int) -> @Sendable (MicInputChange) -> Void {
        { [weak self] change in
            Task { @MainActor in self?.micInputChanged(change, take: takeID) }
        }
    }

    /// One line while the take records on: the input it switched to, or that it came back after a stall.
    func micInputChanged(_ change: MicInputChange, take takeID: Int) {
        guard activeTake?.id == takeID, let session = recording, session.takeID == takeID, session.isRunning else { return }
        ParolaLog.notice(.audioRecording, "a take's microphone came back by itself")
        if case .switched(let name) = change { noteTakeMicDevice(name, take: takeID) }
        let covered = exportNotice
        exportNotice = ExportNotice(
            message: Self.micInputMessage(for: change), failures: [], folder: nil, tone: .info, forTake: takeID, whileTakeRuns: true
        )
        keepCovered(covered, take: takeID)
    }

    /// What a mic take's capture calls once its input is gone for good.
    func micCaptureEndHandler(take takeID: Int) -> @Sendable () -> Void {
        { [weak self] in
            Task { @MainActor in self?.micCaptureEnded(take: takeID) }
        }
    }

    /// The take stops as Stop stops it and keeps what it recorded until then.
    func micCaptureEnded(take takeID: Int) {
        guard activeTake?.id == takeID, liveSource != nil, let session = recording, session.takeID == takeID, session.isRunning else { return }
        ParolaLog.notice(.audioRecording, "a take's microphone stopped for good")
        stopTakeOnItsOwn(takeID, saying: Self.micStoppedTakeMessage())
    }

    /// What a take's captures call when a file stops taking writes, as when its folder is deleted.
    func takeWriteFailedHandler(take takeID: Int) -> @Sendable (String) -> Void {
        { [weak self] reason in
            Task { @MainActor in self?.takeWriteFailed(take: takeID, reason: reason) }
        }
    }

    /// The take stops at once and keeps what landed. The free-space watch can miss a full disk: it counts what macOS could free.
    func takeWriteFailed(take takeID: Int, reason: String) {
        guard activeTake?.id == takeID, let session = recording, session.takeID == takeID, session.isRunning else { return }
        ParolaLog.error(.audioRecording, "a take's file stopped taking writes; stopping the take")
        stopTakeOnItsOwn(takeID, saying: Self.writeFailedTakeMessage(for: reason))
    }

    nonisolated static func writeFailedTakeMessage(for reason: String, bundle: Bundle = .main) -> String {
        if reason == FixedFailureText.recordingDiskFull {
            return String(localized: "The disk is full, so Parola stopped the recording. What was saved is kept.", bundle: bundle)
        }
        return String(localized: "Parola couldn't keep writing the recording to disk, so it stopped it.", bundle: bundle)
    }

    nonisolated static func micInputMessage(for change: MicInputChange, bundle: Bundle = .main) -> String {
        switch change {
        case .switched(let name):
            String(localized: "Switched to \(name).", bundle: bundle)
        case .resumed(let name?):
            String(localized: "The microphone stopped; recording continues on \(name).", bundle: bundle)
        case .resumed(nil):
            String(localized: "The microphone stopped for a moment; recording continues.", bundle: bundle)
        }
    }

    nonisolated static func micStoppedTakeMessage(bundle: Bundle = .main) -> String {
        String(localized: "The microphone stopped sending audio, so Parola stopped the recording.", bundle: bundle)
    }
}
