import Foundation
import os

/// Hooks the app installs at launch so App Intents can run in-app work (stop a recording, transcribe a file, open an entry) and return the resulting transcript text. Intents that find a hook missing fail with a plain "not available" error, except Open Last Transcript and Open Transcript, which fall back to reading the library and posting `.parolaOpenEntry`.
@MainActor
public enum IntentPerformers {
    public static var startRecording: (@MainActor () async throws -> Void)?
    public static var stopRecording: (@MainActor () async throws -> String)?
    /// Dictation starts and stops in the app's own process only.
    public static var startDictation: (@MainActor () -> Void)?
    public static var stopDictation: (@MainActor () -> Void)?
    public static var transcribeFile: (@MainActor (URL, TranscribeFileRequest) async throws -> String)?
    /// The ids of the models on this Mac, as the app lists them, for the Transcribe File action's model picker.
    public static var installedModels: (@MainActor () -> [String])?
    public static var openEntry: (@MainActor (String) async throws -> Void)?
    public static var openLatest: (@MainActor () async throws -> String)?
    /// The export options the app saved for a format, so a Shortcut's file matches an export from the app.
    public static var exportSpec: (@MainActor (ExportFormat) -> ExportSpec)?

    /// What looks for personal data in the text a Shortcut is handed; nil, or a hook that answers nil, hands it over as it is.
    public static var personalDataFinder: (@MainActor () -> PersonalDataFinder?)?

    /// The app's own store, so intents read what the app holds instead of a second reader.
    public nonisolated static let library = OSAllocatedUnfairLock<LibraryStore?>(initialState: nil)

    /// The title the app's library shows for an entry, so Shortcuts names a transcript the same way.
    public nonisolated static let entryTitle = OSAllocatedUnfairLock<(@Sendable (LibraryEntry) -> String)?>(initialState: nil)
}
