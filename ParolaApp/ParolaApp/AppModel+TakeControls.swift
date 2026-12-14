import Foundation
import ParolaCore

/// A take left paused long enough to remind you of it.
struct StillPausedTake: Equatable, Sendable {
    let takeID: Int
    let takeTitle: String
}

extension AppModel {
    // MARK: - Microphone mute

    /// The take records a microphone you can mute: a microphone take, or a meeting whose own microphone track is in it. A meeting with that setting off, or one whose microphone never came up, has none.
    var takeHasMicrophone: Bool {
        guard let take = recording, take.isRunning else { return false }
        switch take.source {
        case .microphone:
            return true
        case .systemAudio:
            guard let state = takeMicTrackState else { return false }
            return state != .unavailable
        }
    }

    /// Mutes or unmutes the take's microphone from this moment; a take that isn't capturing, or has no microphone, can't be muted.
    @discardableResult
    func setTakeMicMuted(_ muted: Bool) -> Bool {
        guard muted != takeMicMuted else { return false }
        if muted {
            guard recording?.isCapturing == true, takeHasMicrophone else { return false }
            takeCaptureMute.hold()
            noteTipUsed(.muteMicrophone)
        } else {
            takeCaptureMute.release()
        }
        takeMicMuted = muted
        return true
    }

    func toggleTakeMicMute() {
        setTakeMicMuted(!takeMicMuted)
    }

    /// The take's captures are down, so a mute held past its Stop ends; a stop that outlived its take leaves the newer take's mute alone.
    func takeCapturesStopped(of takeID: Int?) {
        guard let takeID, recording?.takeID == takeID else { return }
        takeCaptureMute.release()
    }

    /// A take that stops capturing, or gives way to another, takes its mute with it; each pause starts the wait for its reminder, and its end takes the reminder away.
    func takeControlsChanged(from old: RecordingSession?) {
        let otherTake = recording?.takeID != old?.takeID
        if takeMicMuted, recording?.isCapturing != true || otherTake { takeMicMuted = false }
        // A stopping take's captures still hear until `takeCapturesStopped`, so its window is let go only there, or here once it ends or gives way.
        if otherTake || recording?.isOver == true { takeCaptureMute.release() }
        guard recording?.state != old?.state || otherTake else { return }
        if let take = recording, take.isPaused {
            watchStillPaused(take.takeID)
        } else {
            stopStillPausedWatch()
        }
    }

    // MARK: - Still paused

    /// How long a take stays paused before one reminder says so.
    nonisolated static let stillPausedAfter: Duration = .seconds(5 * 60)

    private func watchStillPaused(_ takeID: Int) {
        stopStillPausedWatch()
        let clock = clock
        stillPausedWatch = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.stillPausedAfter, clock: clock)
            guard !Task.isCancelled, let self, let take = self.recording, take.takeID == takeID, take.isPaused else { return }
            self.stillPausedWatch = nil
            self.stillPausedTake = StillPausedTake(takeID: takeID, takeTitle: take.title)
        }
    }

    /// A resume, the take's end or a pause the Mac's sleep made, which has a notice of its own.
    func stopStillPausedWatch() {
        stillPausedWatch?.cancel()
        stillPausedWatch = nil
        if stillPausedTake != nil { stillPausedTake = nil }
    }

    func stillPausedTakeChanged(from old: StillPausedTake?) {
        guard stillPausedTake != old else { return }
        if let paused = stillPausedTake {
            noteStillPaused(paused)
            meetingNotifier?.stillPausedRaised(paused)
        } else {
            dropStillPausedNotice()
            meetingNotifier?.stillPausedLowered()
        }
    }

    private func noteStillPaused(_ paused: StillPausedTake) {
        let covered = exportNotice
        let notice = ExportNotice(
            message: Self.stillPausedMessage(), failures: [], folder: nil, tone: .info,
            actions: [
                ExportNotice.Action(title: String(localized: "Resume"), handler: .resumeTake(paused.takeID)),
                ExportNotice.Action(title: String(localized: "Finish"), handler: .finishTake(paused.takeID)),
            ],
            whileTakeRuns: true
        )
        exportNotice = notice
        stillPausedNoticeID = notice.id
        keepCovered(covered, take: paused.takeID)
    }

    private func dropStillPausedNotice() {
        guard let id = stillPausedNoticeID else { return }
        stillPausedNoticeID = nil
        if exportNotice?.id == id { exportNotice = nil }
    }

    nonisolated static func stillPausedMessage(bundle: Bundle = .main) -> String {
        let minutes = Int(stillPausedAfter.components.seconds / 60)
        return String(localized: "Recording paused for \(minutes) minutes", bundle: bundle)
    }
}
