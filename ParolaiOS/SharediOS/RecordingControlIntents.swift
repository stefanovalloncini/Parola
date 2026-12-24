import AppIntents
import os

/// The app installs these at launch; the intents themselves run in the app's process.
@MainActor
enum RecordingPerformers {
    static var startTake: (() async throws -> Void)?
    static var stopTake: (() async -> Void)?
    static var pauseTake: (() -> Void)?
    static var resumeTake: (() async -> Void)?
    static var markMoment: (() -> Void)?

    static func installed<Hook>(_ hook: Hook?, named name: String) throws -> Hook {
        guard let hook else {
            Logger(subsystem: "app.parola", category: "intents").error("no \(name, privacy: .public) performer is installed")
            throw RecordingIntentError.unavailable
        }
        return hook
    }
}

enum RecordingIntentError: Error, CustomLocalizedStringResourceConvertible {
    case unavailable
    case stillSaving
    case captionsDuringTake
    case captionsDuringDictation
    case downloadNeedsApp
    case liveActivitiesOff

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .unavailable:
            LocalizedStringResource("Parola can't do this right now. Open the app and try again.", table: "RecordingActivity")
        case .stillSaving:
            LocalizedStringResource("The last recording is still being saved. Try again in a moment.", table: "RecordingActivity")
        case .captionsDuringTake:
            LocalizedStringResource("Live captions can't run while you're recording.", table: "RecordingActivity")
        case .captionsDuringDictation:
            LocalizedStringResource("Live captions can't run while you're dictating.", table: "RecordingActivity")
        case .downloadNeedsApp:
            LocalizedStringResource("Not recording. Open Parola to download the model first.", table: "RecordingActivity")
        case .liveActivitiesOff:
            LocalizedStringResource("Not recording. Turn on Live Activities for Parola in the Settings app, or start the recording in Parola.", table: "RecordingActivity")
        }
    }
}

struct StopTakeIntent: LiveActivityIntent {
    static let title = LocalizedStringResource("Stop Recording", table: "RecordingActivity")
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        try await RecordingPerformers.installed(RecordingPerformers.stopTake, named: "stop")()
        return .result()
    }
}

struct PauseTakeIntent: LiveActivityIntent {
    static let title = LocalizedStringResource("Pause Recording", table: "RecordingActivity")
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        try RecordingPerformers.installed(RecordingPerformers.pauseTake, named: "pause")()
        return .result()
    }
}

struct ResumeTakeIntent: LiveActivityIntent {
    static let title = LocalizedStringResource("Resume Recording", table: "RecordingActivity")
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        try await RecordingPerformers.installed(RecordingPerformers.resumeTake, named: "resume")()
        return .result()
    }
}

struct MarkMomentIntent: LiveActivityIntent {
    static let title = LocalizedStringResource("Mark Moment", table: "RecordingActivity")
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        try RecordingPerformers.installed(RecordingPerformers.markMoment, named: "mark")()
        return .result()
    }
}

struct RecordControlIntent: SetValueIntent, AudioRecordingIntent {
    static let title = LocalizedStringResource("Record", table: "RecordingActivity")
    static let isDiscoverable = false

    @Parameter(title: LocalizedStringResource("Recording", table: "RecordingActivity"))
    var value: Bool

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        if value {
            try await RecordingPerformers.installed(RecordingPerformers.startTake, named: "start")()
        } else {
            try await RecordingPerformers.installed(RecordingPerformers.stopTake, named: "stop")()
        }
        return .result()
    }
}
