import Foundation
import ParolaCore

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
        } else {
            takeCaptureMute.release()
        }
        takeMicMuted = muted
        return true
    }

    func toggleTakeMicMute() {
        setTakeMicMuted(!takeMicMuted)
    }

    /// A take that stops capturing, or gives way to another, takes its mute with it.
    func takeControlsChanged(from old: RecordingSession?) {
        if takeMicMuted, recording?.isCapturing != true || recording?.takeID != old?.takeID {
            setTakeMicMuted(false)
        }
    }
}
