import AppKit
import Foundation
import ParolaCore

/// What the Mac's sleep did, so the wake can undo it.
struct SleepNote {
    /// The take paused for the sleep, or the one the user had already paused; nil when none was capturing.
    var takeID: Int?
    /// The take was recording, not paused by the user, when the Mac went to sleep.
    var takeWasRecording = false
    var captionsWereOn = false
    var captionsStopped: Task<Void, Never>?
}

extension AppModel {
    /// A Mac that slept less than this carries a paused take on by itself; after a longer sleep, Resume is one click away.
    nonisolated static let sleepResumeLimit: TimeInterval = 10 * 60

    /// The Mac is going to sleep: the take on the Stage pauses from that moment and its checkpoint is written, and Live Captions stop and keep their lines.
    func systemWillSleep(at moment: Date = Date()) {
        // A second sleep before any wake adds to what the first one did.
        var note = sleepNote ?? SleepNote()
        endDictationTakeWithoutTyping()
        if recording?.isArming == true {
            cancelArmingTake()
        } else if let take = controlledTake, let session = recording, session.isCapturing {
            if note.takeID != take.id { note = SleepNote(captionsWereOn: note.captionsWereOn, captionsStopped: note.captionsStopped) }
            note.takeID = take.id
            if session.state == .recording, pauseTake(at: moment) {
                note.takeWasRecording = true
                stopStillPausedWatch()
            }
            writeRecordingCheckpoint()
        }
        if let captions = liveCaptions, captions.isActive {
            note.captionsWereOn = true
            note.captionsStopped = Task { await captions.stop() }
        }
        sleepNote = note
    }

    /// A paste now could land in the lock screen, or in whatever has focus once the Mac is back, so the take being dictated ends and goes only to History.
    func endDictationTakeWithoutTyping() {
        dictationController.holdTake()
    }

    /// The Mac woke after `asleepFor` seconds. A short sleep resumes the take it paused and starts the captions again; a long one leaves the take paused with a notice and the captions off.
    func systemDidWake(asleepFor: TimeInterval) async {
        guard let note = sleepNote else { return }
        sleepNote = nil
        let short = asleepFor < Self.sleepResumeLimit
        let captions = Task { await wakeCaptions(after: note, short: short) }
        await wakeTake(after: note, short: short)
        await captions.value
    }

    private func wakeCaptions(after note: SleepNote, short: Bool) async {
        guard note.captionsWereOn, let captions = liveCaptions else { return }
        await note.captionsStopped?.value
        if short { await captions.resumeAfterSleep() }
    }

    private func wakeTake(after note: SleepNote, short: Bool) async {
        guard let takeID = note.takeID, let take = controlledTake, take.id == takeID, recording?.isPaused == true else { return }
        let restarts = queueCaptureRestarts(of: take)
        if take.source == .microphone { nameTakeDevice(take) }
        let ownBack = await restarts.own.value
        guard recording?.takeID == takeID, recording?.isCapturing == true else { return }
        guard ownBack else {
            stopTakeOnItsOwn(takeID, saying: Self.microphoneDidNotComeBackMessage())
            return
        }
        if note.takeWasRecording, recording?.isPaused == true {
            if short { resumeTake() } else { noteSleepPause(take: takeID) }
        }
        // The microphone track has its own queue, so a wedged input never holds up the Mac audio's resume.
        if await restarts.micTrack?.value == false, recording?.takeID == takeID, recording?.isCapturing == true,
           var track = micTrack, track.takeID == takeID {
            _ = micTrackStalled(&track, take: takeID, heard: track.capture?.levelMeter.lastReadingAt != nil)
        }
    }

    struct CaptureRestarts {
        let own: Task<Bool, Never>
        let micTrack: Task<Bool, Never>?
    }

    /// Each restart waits behind the pause writes of the capture it belongs to, so it runs after the pause landed and before any resume. The Mac audio has nothing to restart.
    private func queueCaptureRestarts(of take: TakeContext) -> CaptureRestarts {
        let capture = liveSource as? any LiveAudioSource
        let stream = streamingSession
        let earlier = takePauseWrites
        let limit = micRestartLimit
        let own = Task { () -> Bool in
            await earlier?.value
            // A wedged input never answers, so the take gives up on it rather than staying paused for good.
            let back = await AsyncTimeout.run(limit) { () -> Bool in
                do {
                    try await capture?.restartCapture()
                    try await stream?.restartCapture()
                    return true
                } catch {
                    ParolaLog.error(.audioCapture, "a take's capture did not come back after the Mac slept", [.error: .error(error)])
                    return false
                }
            }
            if back == nil { ParolaLog.error(.audioCapture, "a take's capture did not answer after the Mac slept") }
            return back ?? false
        }
        takePauseWrites = Task { _ = await own.value }
        guard let mic = micTrack?.capture, micTrack?.takeID == take.id else { return CaptureRestarts(own: own, micTrack: nil) }
        let micEarlier = micTrackPauseWrites
        let micRestart = Task { () -> Bool in
            await micEarlier?.value
            let back = await AsyncTimeout.run(limit) { () -> Bool in
                do {
                    try await mic.restartCapture()
                    return true
                } catch {
                    ParolaLog.error(.audioCapture, "a meeting's microphone track did not come back after the Mac slept", [.error: .error(error)])
                    return false
                }
            }
            return back ?? false
        }
        micTrackPauseWrites = Task { _ = await micRestart.value }
        return CaptureRestarts(own: own, micTrack: micRestart)
    }

    private func noteSleepPause(take takeID: Int) {
        let covered = exportNotice
        let notice = ExportNotice(
            message: Self.sleepPausedMessage(), failures: [], folder: nil, tone: .info,
            actions: [ExportNotice.Action(title: String(localized: "Show"), handler: .showTake(takeID))], whileTakeRuns: true
        )
        exportNotice = notice
        sleepNoticeID = notice.id
        keepCovered(covered, take: takeID)
    }

    /// Resume takes the notice away, and so does the take's end.
    func dropSleepNotice() {
        guard let id = sleepNoticeID else { return }
        sleepNoticeID = nil
        if exportNotice?.id == id { exportNotice = nil }
    }

    nonisolated static func sleepPausedMessage(bundle: Bundle = .main) -> String {
        String(localized: "Your Mac slept, so the recording paused. Resume when you're ready.", bundle: bundle)
    }

    nonisolated static func microphoneDidNotComeBackMessage(bundle: Bundle = .main) -> String {
        String(localized: "The microphone didn't come back after your Mac slept, so Parola stopped the recording.", bundle: bundle)
    }
}
