import AppIntents
import Foundation

public struct StartDictationIntent: AppIntent {
    public static let title: LocalizedStringResource = "Start Dictation"
    public static let description = IntentDescription("Starts a push-to-talk dictation session in Parola.")
    public static let openAppWhenRun: Bool = false
    #if os(iOS)
    public static let isDiscoverable: Bool = false
    #endif

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        guard let startDictation = IntentPerformers.startDictation else { throw ParolaIntentError.unavailable }
        startDictation()
        return .result()
    }
}

public struct StopDictationIntent: AppIntent {
    public static let title: LocalizedStringResource = "Stop Dictation"
    public static let description = IntentDescription("Stops the current dictation session in Parola and inserts the result.")
    public static let openAppWhenRun: Bool = false
    #if os(iOS)
    public static let isDiscoverable: Bool = false
    #endif

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        guard let stopDictation = IntentPerformers.stopDictation else { throw ParolaIntentError.unavailable }
        stopDictation()
        return .result()
    }
}
