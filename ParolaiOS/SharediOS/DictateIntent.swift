#if PAROLA_KEYBOARD
import AppIntents

/// The app installs this at launch; the intent itself runs in the app's process.
@MainActor
enum DictationPerformer {
    static var open: (() async -> Void)?
}

struct OpenDictationIntent: AppIntent {
    static let title = LocalizedStringResource("Dictate", table: "RecordingActivity")
    static let isDiscoverable = false
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        try await RecordingPerformers.installed(DictationPerformer.open, named: "dictation")()
        return .result()
    }
}
#endif
