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
            startRecording(source: .systemAudio)
            return
        }
        startMeetingRecording(appName: app)
    }

    /// A call in progress records the app that holds it; a browser call records the whole mix, because a browser's call audio plays from helpers the taps' bundle match misses. A name with no call behind it keeps its vendor's IDs.
    func startMeetingRecording(appName: String) {
        let call = meetingDetector.call(named: appName)
        let bundleIDs: Set<String>
        if let call {
            bundleIDs = call.isBrowser ? [] : [call.bundleID]
        } else {
            bundleIDs = MeetingDetector.bundleIDs(forAppName: appName)
        }
        if meetingCaptureAppOnly { pendingCaptureBundleIDs = bundleIDs }
        pendingSourceAppBundleID = installedBundleID(call.map { [$0.bundleID] } ?? bundleIDs)
        pendingCallApp = call?.bundleID
        meetingDetectedApp = nil
        pendingRecordingCategory = .meeting
        startRecording(source: .systemAudio)
    }

    /// A call began in `appName`; it is offered, unless that would stomp work in flight.
    func meetingCallStarted(_ appName: String) {
        detectedMeetingAppName = appName
        // A presented alert's title never updates, so keep the first prompt — accept
        // and decline must act on the app name the user is actually reading.
        if meetingPromptMayShow, meetingDetectedApp == nil { meetingDetectedApp = appName }
    }

    /// A call that ended no longer offers its meeting in the Record menu or the menu bar, and its prompt goes, unsnoozed.
    func meetingAppQuit(_ appName: String) {
        if detectedMeetingAppName == appName { detectedMeetingAppName = meetingDetector.calls.last?.name }
        if meetingDetectedApp == appName { meetingDetectedApp = nil }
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
