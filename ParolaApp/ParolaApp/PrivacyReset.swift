import Foundation
import ParolaCore

/// A privacy service, by the name `tccutil` gives it.
enum PrivacyService: String, Sendable, CaseIterable, LogSafe {
    case microphone = "Microphone"
    case screenCapture = "ScreenCapture"
    case audioCapture = "AudioCapture"
    case accessibility = "Accessibility"

    var logToken: String { rawValue }
}

/// Clears this build's own answer for one privacy service, so macOS asks again. It is the way out of a grant that
/// System Settings shows as on but that belongs to another build of Parola; resetting its own bundle needs no admin rights.
struct PrivacyReset: Sendable {
    let bundleID: String?
    let run: @Sendable (_ arguments: [String]) async -> Bool

    func reset(_ service: PrivacyService) async -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return false }
        let done = await run(["reset", service.rawValue, bundleID])
        if done {
            ParolaLog.notice(.appPermissions, "reset the \(service) permission")
        } else {
            ParolaLog.error(.appPermissions, "could not reset the \(service) permission")
        }
        return done
    }

    static let live = PrivacyReset(bundleID: Bundle.main.bundleIdentifier, run: runTCCUtil)

    /// What a launch without permission side effects gets, as a test host does: it never reaches `tccutil`.
    static let inert = PrivacyReset(bundleID: nil) { _ in false }

    static func forLaunch(sideEffects: Set<BootstrapSideEffect>) -> PrivacyReset {
        sideEffects.contains(.capturePermissionChecks) ? .live : .inert
    }

    private static func runTCCUtil(_ arguments: [String]) async -> Bool {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: false)
            }
        }
    }
}

extension RecordingSession.Permission {
    var privacyService: PrivacyService {
        switch self {
        case .microphone: .microphone
        case .screenRecording: .screenCapture
        case .systemAudioRecording: .audioCapture
        }
    }

    /// Whether a failure on this permission can come from a grant macOS shows as on but no longer honours, so Reset and
    /// ask again is worth offering. `coreText` is Core's sentence for a microphone failure; nil for a refused request.
    static func mayBeStale(_ permission: Self?, coreText: String?) -> Bool {
        switch permission {
        case .screenRecording?, .systemAudioRecording?:
            return true
        case .microphone?:
            guard let coreText else { return true }
            return [FixedFailureText.microphoneSilent, FixedFailureText.microphoneNotStarted, FixedFailureText.microphoneUnavailable]
                .contains(coreText)
        case nil:
            return false
        }
    }
}
