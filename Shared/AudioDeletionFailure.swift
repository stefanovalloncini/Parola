import Foundation
import ParolaCore

/// Why an entry kept its audio, in the app's words.
enum AudioDeletionFailure {
    static func message(for error: any Error) -> String {
        switch error as? LibraryStore.AudioDeletionRefusal {
        case .inRecentlyDeleted:
            String(localized: "This transcript is in Recently Deleted.")
        case .noAudio:
            String(localized: "This transcript came in without its audio.")
        case .noWords:
            String(localized: "This recording has no transcribed words yet, so its audio is all it holds.")
        case .transcriptUnreadable:
            String(localized: "Parola couldn't read this transcript, so the audio was kept.")
        case nil:
            String(localized: "The audio wasn't deleted. \(FailureText.message(for: error))")
        }
    }
}
