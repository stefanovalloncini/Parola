import Foundation
import ParolaCore

extension AppModel {
    /// What a take's microphone calls when it brought itself back on another input or after a stall; `namesDevice` is false for a meeting's own track, whose take is named for the Mac audio.
    func micInputHandler(take takeID: Int, namesDevice: Bool) -> @Sendable (MicInputChange) -> Void {
        { [weak self] change in
            Task { @MainActor in self?.micInputChanged(change, take: takeID, namesDevice: namesDevice) }
        }
    }

    /// One line while the take records on: the input it switched to, or that it came back after a stall.
    func micInputChanged(_ change: MicInputChange, take takeID: Int, namesDevice: Bool) {
        guard activeTake?.id == takeID, let session = recording, session.takeID == takeID, session.isRunning else { return }
        ParolaLog.notice(.audioRecording, "a take's microphone came back by itself")
        if namesDevice, case .switched(let name) = change { updateSession(of: takeID) { $0.device = name } }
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

    /// The take stops at once and keeps what landed; a full disk is left to the free-space watch.
    func takeWriteFailed(take takeID: Int, reason: String) {
        guard reason != FixedFailureText.recordingDiskFull,
              activeTake?.id == takeID, let session = recording, session.takeID == takeID, session.isRunning else { return }
        ParolaLog.error(.audioRecording, "a take's file stopped taking writes; stopping the take")
        stopTakeOnItsOwn(takeID, saying: Self.writeFailedTakeMessage())
    }

    nonisolated static func writeFailedTakeMessage(bundle: Bundle = .main) -> String {
        String(localized: "Parola couldn't keep writing the recording to disk, so it stopped the recording.", bundle: bundle)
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

    nonisolated static func micStoppedSendingMessage(bundle: Bundle = .main) -> String {
        String(localized: "The microphone stopped sending audio.", bundle: bundle)
    }

    nonisolated static func micStoppedTakeMessage(bundle: Bundle = .main) -> String {
        String(localized: "The microphone stopped sending audio, so Parola stopped the recording.", bundle: bundle)
    }
}
