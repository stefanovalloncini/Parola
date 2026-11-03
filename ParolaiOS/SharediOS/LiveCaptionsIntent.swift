import AppIntents

/// The app installs this at launch; the intent itself runs in the app's process.
@MainActor
enum LiveCaptionsPerformer {
    static var set: ((Bool) async throws -> Void)?
}

struct SetLiveCaptionsIntent: SetValueIntent {
    static let title = LocalizedStringResource("Live Captions")
    static let description = IntentDescription("Opens or closes Live Captions in Parola.")
    static let openAppWhenRun = true

    @Parameter(title: "On")
    var value: Bool

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await RecordingPerformers.installed(LiveCaptionsPerformer.set, named: "live captions")(value)
        return .result()
    }
}
