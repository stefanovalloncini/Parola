import AVFoundation
import Foundation
import ParolaCore

extension AppModel {
    /// Reset and ask again: clears Parola's answer for `service`, then asks for it the way a first launch does. When the
    /// reset fails, the service's pane in System Settings opens instead.
    func resetAndAskAgain(_ service: PrivacyService) async {
        guard privacyReset.bundleID != nil else { return }
        ParolaLog.notice(.appPermissions, "reset and ask again for the \(service) permission, now \(privacyAnswer(for: service))")
        guard await privacyReset.reset(service) else {
            openPrivacyPane(service)
            return
        }
        if let privacyAsk {
            await privacyAsk(service)
            return
        }
        switch service {
        case .microphone:
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            dictationPermissions.refresh()
        case .screenCapture:
            capturePermissions.requestScreenRecording()
        case .audioCapture:
            capturePermissions.requestSystemAudio()
        case .accessibility:
            dictationPermissions.promptForAccessibility()
            dictationPermissions.beginWatchingForGrant()
        }
    }

    /// What macOS answers for a permission a capture was refused on, logged after the capture's own lines with its format, so a
    /// report tells a refusal from a grant it no longer honours.
    func logPermissionAnswer(_ permission: RecordingSession.Permission) {
        let service = permission.privacyService
        ParolaLog.notice(.appPermissions, "capture failed on the \(service) permission, which macOS answers \(privacyAnswer(for: service))")
    }

    func privacyAnswer(for service: PrivacyService) -> PermissionState {
        switch service {
        case .microphone:
            PermissionState(AVCaptureDevice.authorizationStatus(for: .audio))
        case .screenCapture:
            PermissionState(granted: capturePermissions.screenRecordingGranted)
        case .audioCapture:
            switch capturePermissions.systemAudioStatus {
            case .granted: .granted
            case .undetermined: .undetermined
            case .denied: .denied
            }
        case .accessibility:
            PermissionState(granted: dictationPermissions.accessibilityGranted)
        }
    }

    private func openPrivacyPane(_ service: PrivacyService) {
        switch service {
        case .microphone: openMicrophonePrivacySettings()
        case .screenCapture: SystemCapturePermissions.openSystemSettings(pane: "Privacy_ScreenCapture")
        case .audioCapture: SystemCapturePermissions.openSystemSettings(pane: "Privacy_AudioCapture")
        case .accessibility: dictationPermissions.openAccessibilitySettings()
        }
    }
}
