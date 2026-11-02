import Foundation
import os

/// Hooks the app installs at launch so App Intents can run in-app work (stop a recording, transcribe a file, open an entry) and return the resulting transcript text. Intents that find a hook missing fail with a plain "not available" error, except Open Last Transcript and Open Transcript, which fall back to reading the library and posting `.parolaOpenEntry`.
@MainActor
public enum IntentPerformers {
    public static var startRecording: (@MainActor () async -> Void)?
    public static var stopRecording: (@MainActor () async throws -> String)?
    public static var transcribeFile: (@MainActor (URL) async throws -> String)?
    public static var openEntry: (@MainActor (String) async throws -> Void)?
    public static var openLatest: (@MainActor () async throws -> String)?

    /// The app's own store, so intents read what the app holds instead of a second reader.
    public nonisolated static let library = OSAllocatedUnfairLock<LibraryStore?>(initialState: nil)
}
