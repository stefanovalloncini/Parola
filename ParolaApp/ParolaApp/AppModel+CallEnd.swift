import Foundation

struct CallEndPrompt: Equatable, Sendable {
    let takeID: Int
    let callName: String
    let takeTitle: String
    /// Set while auto-stop counts down; the take finishes at this moment unless it is kept.
    var finishes: Date?
}

extension AppModel {
    /// The take bound to a call asks to finish when that call ends.
    func meetingCallEnded(_ call: MeetingDetector.Call, ending: MeetingDetector.Ending) {
        guard let take = activeTake, take.callApp == call.bundleID,
              let session = recording, session.takeID == take.id, session.isCapturing else { return }
        if ending.quit, takeEndsWithItsApp(take) { return }
        callEndPrompt = CallEndPrompt(takeID: take.id, callName: call.name, takeTitle: session.title, finishes: nil)
    }

    /// An app-only take with no microphone track stops by itself once its app quits, so a question would only flash.
    private func takeEndsWithItsApp(_ take: TakeContext) -> Bool {
        let micRecords = micTrack?.takeID == take.id && micTrack?.capture != nil && takeMicTrackState?.isLost != true
        return !take.captureTargets.isEmpty && !micRecords
    }

    /// A call that starts again in the take's app is a rejoin, and the question goes.
    func meetingCallBegan(_ call: MeetingDetector.Call) {
        guard let prompt = callEndPrompt, activeTake?.id == prompt.takeID, activeTake?.callApp == call.bundleID else { return }
        callEndPrompt = nil
    }

    func finishRecordingAfterCall() {
        guard let prompt = callEndPrompt else { return }
        callEndPrompt = nil
        guard activeTake?.id == prompt.takeID else { return }
        stopTake()
    }

    func keepRecordingAfterCall() {
        callEndPrompt = nil
    }

    func callEndPromptChanged(from old: CallEndPrompt?) {
        guard callEndPrompt != old else { return }
        callEndCountdownTask?.cancel()
        callEndCountdownTask = nil
        if let callEndPrompt {
            meetingNotifier?.callEndRaised(callEndPrompt)
        } else {
            meetingNotifier?.callEndLowered()
        }
    }

    /// The prompt belongs to a take that is still recording; one that stopped, finished or was replaced takes it away.
    func reviewCallEndPrompt() {
        guard let prompt = callEndPrompt else { return }
        if recording?.takeID == prompt.takeID, recording?.isCapturing == true { return }
        callEndPrompt = nil
    }
}
