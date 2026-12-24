import Foundation

/// The alert title that goes with a warning, so each one says what failed.
enum WarningTitle: CaseIterable, Sendable {
    case libraryNotSaved
    case savedWithoutAudio
    case translationNotSaved
    case favoriteNotSaved
    case flagNotSaved
    case dictationAudioNotPlayed
    case dictationNotInserted
    case dictationNotTranscribed
    case transcriptNotKept
    case previousNotKept
    case undoFailed
    case audioNotDeleted
    case audioKept
    case notTrimmed
    case originalNotRestored
    case meetingsNotImported
    case csvNotExported
    case somethingWentWrong

    func text(bundle: Bundle = .main) -> String {
        switch self {
        case .libraryNotSaved: String(localized: "Couldn't save to your library", bundle: bundle)
        case .savedWithoutAudio: String(localized: "Saved without audio", bundle: bundle)
        case .translationNotSaved: String(localized: "Couldn't save the translation", bundle: bundle)
        case .favoriteNotSaved: String(localized: "Couldn't save the favorite", bundle: bundle)
        case .flagNotSaved: String(localized: "Couldn't save the flag", bundle: bundle)
        case .dictationAudioNotPlayed: String(localized: "Couldn't play the audio", bundle: bundle)
        case .dictationNotInserted: String(localized: "Couldn't insert the text", bundle: bundle)
        case .dictationNotTranscribed: String(localized: "Couldn't transcribe again", bundle: bundle)
        case .transcriptNotKept: String(localized: "Couldn't keep this transcript", bundle: bundle)
        case .previousNotKept: String(localized: "Couldn't keep the previous transcript", bundle: bundle)
        case .undoFailed: String(localized: "Couldn't undo that", bundle: bundle)
        case .audioNotDeleted: String(localized: "Couldn't delete the audio", bundle: bundle)
        case .audioKept: String(localized: "Audio kept", bundle: bundle)
        case .notTrimmed: String(localized: "Couldn't trim the recording", bundle: bundle)
        case .originalNotRestored: String(localized: "Couldn't restore the original", bundle: bundle)
        case .meetingsNotImported: String(localized: "Couldn't import the meetings", bundle: bundle)
        case .csvNotExported: String(localized: "Couldn't export the CSV file", bundle: bundle)
        case .somethingWentWrong: String(localized: "Something went wrong", bundle: bundle)
        }
    }
}

extension AppModel {
    /// Raises the warning alert under a title that fits what failed.
    func warn(_ message: String, title: WarningTitle) {
        nonFatalWarningTitle = title
        nonFatalWarning = message
    }

    var nonFatalWarningTitleText: String {
        (nonFatalWarningTitle ?? .somethingWentWrong).text()
    }
}
