import Foundation
import SwiftUI
import ParolaCore

extension AppModel {

    /// What a take files as when its Record names no category: Mac audio is a meeting, the microphone a note.
    nonisolated static func defaultCategory(for source: RecordSource) -> EntryCategory {
        switch source {
        case .microphone: .transcription
        case .systemAudio: .meeting
        }
    }

    func startMeetingRecording() {
        guard let app = meetingDetectedApp else {
            meetingDetectedApp = nil
            pendingRecordingCategory = .meeting
            pendingMeetingRecording = true
            startRecording(source: .systemAudio)
            return
        }
        startMeetingRecording(appName: app)
    }

    /// A call in progress records the app that holds it; a browser call records the whole mix, because a browser's call audio plays from helpers the taps' bundle match misses. With `WholeMacTap` on, it records the browser if that has an audio process at Record. A name with no call behind it keeps its vendor's IDs.
    func startMeetingRecording(appName: String, automatically: Bool = false) {
        let call = meetingDetector.call(named: appName)
        let bundleIDs: Set<String>
        if let call {
            let tapsBrowser = call.isBrowser && WholeMacTap.isEnabled(in: defaults) && settings.meetingCaptureAppOnly
                && !takeAppProcessObjects([call.bundleID]).isEmpty
            bundleIDs = call.isBrowser && !tapsBrowser ? [] : [call.bundleID]
        } else {
            bundleIDs = MeetingDetector.bundleIDs(forAppName: appName)
        }
        if settings.meetingCaptureAppOnly { pendingCaptureBundleIDs = CallActivity.captureIDs(for: bundleIDs) }
        pendingSourceAppBundleID = installedBundleID(call.map { [$0.bundleID] } ?? bundleIDs)
        pendingCallApp = call?.bundleID
        pendingAutoRecordCall = automatically ? appName : nil
        meetingDetectedApp = nil
        pendingRecordingCategory = .meeting
        pendingMeetingRecording = true
        startRecording(source: .systemAudio)
    }

    /// A call began in `appName`: recorded at once when auto-record is on, else offered, unless that would stomp work in flight.
    func meetingCallStarted(_ appName: String) {
        detectedMeetingAppName = appName
        if takeIsRunning {
            if !takeRecords(meetingDetector.call(named: appName)) { callHeldByTake = appName }
            return
        }
        if calendarMeetings.recordsJoined(appName) { return }
        if settings.meetingAutoRecord {
            if canRecordCallAutomatically, !calendarMeetings.turnedAway(appName) { startMeetingRecording(appName: appName, automatically: true) }
            return
        }
        if calendarMeetings.takesCall(appName) { return }
        // A presented alert's title never updates, so keep the first prompt — accept
        // and decline must act on the app name the user is actually reading.
        if meetingPromptMayShow, meetingDetectedApp == nil { meetingDetectedApp = appName }
    }

    /// The take under way already records `call`: the call it was started for, or, for Mac audio started with no call of its own, any app its capture takes in.
    private func takeRecords(_ call: MeetingDetector.Call?) -> Bool {
        guard let take = activeTake, take.source == .systemAudio else { return false }
        if let own = take.callApp { return own == call?.bundleID }
        guard let call else { return true }
        return take.captureTargets.isEmpty || take.captureTargets.contains(call.bundleID)
    }

    /// Once the take that held a call back is over, and its run with it, the call is offered as a fresh one is, if it is still on.
    func offerCallHeldByTake() {
        guard let held = callHeldByTake, !takeIsRunning, !quitPending else { return }
        guard meetingDetector.call(named: held) != nil else {
            callHeldByTake = nil
            return
        }
        let mayOffer = settings.meetingAutoRecord ? canRecordCallAutomatically : meetingPromptMayShow && meetingDetectedApp == nil
        guard mayOffer else { return }
        callHeldByTake = nil
        meetingDetector.fire(appName: held)
    }

    /// A file transcription in progress doesn't stop it, since Record stops that run and queues it again; a take, a take's run or a prompt does.
    private var canRecordCallAutomatically: Bool {
        !takeIsRunning && takeRun == nil && meetingDetectedApp == nil && !recordingActive && !quitPending
    }

    /// A take a call started without asking says so once its capture is up or it failed to begin, and takes the notice back when it ends.
    func callTakeChanged(from old: RecordingSession?) {
        reviewCallEndPrompt()
        comeForwardIfStartFailed(from: old)
        guard let auto = autoRecordedTake else { return }
        guard let session = recording, session.takeID == auto.takeID else {
            if old?.takeID == auto.takeID { meetingNotifier?.callRecordingEnded() }
            return
        }
        switch session.state {
        case .recording where old?.isArming == true:
            meetingNotifier?.callRecordingStarted(takeID: auto.takeID, callName: auto.callName)
        case .failed(let message) where session.failedWhile == .starting && old?.failureMessage == nil:
            meetingNotifier?.callRecordingFailed(message)
        default:
            break
        }
        if !session.isCapturing { meetingNotifier?.callRecordingEnded() }
    }

    /// A meeting or system audio take that could not start while Parola was out of sight: the window comes forward once, with the failure on its Stage.
    private func comeForwardIfStartFailed(from old: RecordingSession?) {
        guard let session = recording, session.source == .systemAudio, case .failed = session.state,
              session.failedWhile == .starting, old?.takeID != session.takeID || old?.failureMessage == nil,
              failedStartCameForward != session.takeID, let comeForward = failedStartComesForward, !isHeadless, !appIsActive() else { return }
        failedStartCameForward = session.takeID
        showStage()
        comeForward()
    }

    /// A call that ended no longer offers its meeting in the Record menu or the menu bar, and its prompt goes, unsnoozed.
    func meetingAppQuit(_ appName: String) {
        if detectedMeetingAppName == appName { detectedMeetingAppName = meetingDetector.calls.last?.name }
        if meetingDetectedApp == appName { meetingDetectedApp = nil }
        if callHeldByTake == appName { callHeldByTake = nil }
        calendarMeetings.callEnded(appName)
    }

    func dismissMeetingPrompt() {
        if let app = meetingDetectedApp {
            meetingDetector.snooze(appName: app)
        }
        meetingDetectedApp = nil
    }

    /// What a call's alert, notification and menu-bar cue lead with; a browser with no service of its own is named as the place.
    nonisolated static func callStartedTitle(for name: String, bundle: Bundle = .main) -> String {
        MeetingDetector.isBrowserName(name)
            ? String(localized: "Call started in \(name)", bundle: bundle)
            : String(localized: "\(name) call started", bundle: bundle)
    }

    nonisolated static func callStartedQuestion(bundle: Bundle = .main) -> String {
        String(localized: "Record it with Parola?", bundle: bundle)
    }
}
