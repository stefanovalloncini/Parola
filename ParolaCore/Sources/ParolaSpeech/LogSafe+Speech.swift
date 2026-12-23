import Foundation
import ParolaCore

/// The engines that can read aloud. The raw value is the log token and the stable name in saved settings.
public enum SpeechEngineKind: String, Sendable, CaseIterable, LogSafe {
    case apple
    case supertonic
    case pocket
    case qwen

    public var logToken: String { rawValue }
}

/// Logs a voice pack by its catalog id (`supertonic-3`, `pocket-tts-italian`), which names no user content.
public struct VoicePackToken: LogSafe {
    public let logToken: String

    public init(_ pack: VoicePack) {
        logToken = pack.id
    }
}
