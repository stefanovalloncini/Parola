import Foundation

/// Mac audio that never came up: System Audio Recording was refused, or macOS held the tap past the take's deadline.
struct SystemAudioDidNotStart: LocalizedError {
    var errorDescription: String? { Self.message() }

    static func message(bundle: Bundle = .main) -> String {
        String(
            localized: "Parola couldn't start recording system audio. Open System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only and allow Parola, then try again.",
            bundle: bundle
        )
    }
}
