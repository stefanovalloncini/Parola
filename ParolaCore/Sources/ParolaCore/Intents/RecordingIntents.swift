import AppIntents
import Foundation

public extension Notification.Name {
    static let parolaStartRecording = Notification.Name("com.parola.startRecording")
    static let parolaSummarizeLast = Notification.Name("com.parola.summarizeLast")
}

public struct StartRecordingIntent: AppIntent {
    public static let title: LocalizedStringResource = "Start Recording"
    public static let description = IntentDescription("Starts a microphone recording in Parola.")
    /// On iPhone the intent is an AudioRecordingIntent, which starts a take without bringing the app forward.
    #if os(iOS)
    public static let openAppWhenRun: Bool = false
    #else
    public static let openAppWhenRun: Bool = true
    #endif

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        if let startRecording = IntentPerformers.startRecording {
            try await startRecording()
        } else {
            NotificationCenter.default.post(name: .parolaStartRecording, object: nil)
        }
        return .result()
    }
}

#if os(iOS)
@available(iOS 18.0, *)
extension StartRecordingIntent: AudioRecordingIntent {}
#endif

public struct StopRecordingIntent: AppIntent {
    public static let title: LocalizedStringResource = "Stop Recording"
    public static let description = IntentDescription("Stops the current recording in Parola and returns the transcript text.")
    public static let openAppWhenRun: Bool = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let stopRecording = IntentPerformers.stopRecording else {
            throw ParolaIntentError.unavailable
        }
        return .result(value: try await stopRecording())
    }
}

public struct SummarizeLastTranscriptIntent: AppIntent {
    public static let title: LocalizedStringResource = "Summarize Last Transcript"
    public static let description = IntentDescription("Generates a summary for your most recent transcript in Parola.")
    public static let openAppWhenRun: Bool = true
    #if os(iOS)
    public static let isDiscoverable: Bool = false
    #endif

    public init() {}

    public func perform() async throws -> some IntentResult {
        await MainActor.run {
            NotificationCenter.default.post(name: .parolaSummarizeLast, object: nil)
        }
        return .result()
    }
}
