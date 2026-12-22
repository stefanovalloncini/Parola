import Foundation

/// Coarse phase of a transcribe call: `preparingAudio` covers the engine's internal decode and
/// chunking before inference, `transcribing` starts with its first output, `checkingLanguages`
/// hears a run Whisper wrote in one language for turns in another, `checkingSignOffs` decodes
/// the windows a closing line came from once more, and `detectingSpeakers` follows the engine
/// when the run asked for speakers.
public enum TranscribeStage: String, Sendable, Codable {
    case preparingAudio
    case transcribing
    case checkingSignOffs
    case checkingLanguages
    case detectingSpeakers
    case mixingTracks
}

/// One line of a run's text as it comes in: where it starts in the recording, in seconds, and what was said.
public struct LiveLine: Codable, Sendable, Equatable {
    public var start: Double
    public var text: String

    public init(start: Double, text: String) {
        self.start = start
        self.text = text
    }
}

/// Observation hooks for a transcribe run. Engines call whichever hooks they can honor;
/// a default-initialized value observes nothing. `onProgress` reports the latest
/// transcribed second of the source audio; in `checkingSignOffs` and `checkingLanguages` it
/// starts again from zero and reports how far the check has got, on the same scale.
/// `onPreparing` reports how far `preparingAudio` has got, from 0 to 1.
/// `onLines` hands over the lines decoded since the last call. Windows are decoded side by side, so they come out of
/// spoken order, and the finished transcript can still word or cut them differently.
/// `onWorkProfile` hands over where the recording holds voice, so a front end can weigh its
/// remaining time by the audio still to decode rather than by position.
public struct TranscribeHandlers: Sendable {
    public var onPartial: (@Sendable (String) -> Void)?
    public var onProgress: (@Sendable (Double) -> Void)?
    public var onStage: (@Sendable (TranscribeStage) -> Void)?
    public var onPreparing: (@Sendable (Double) -> Void)?
    public var onWorkProfile: (@Sendable (VoicedProfile) -> Void)?
    public var onLines: (@Sendable ([LiveLine]) -> Void)?
    /// Window loudness from an engine that already decoded the audio, so the energy pass skips its sweep.
    var onWindowEnergies: (@Sendable ([Double]) -> Void)?

    public init(
        onPartial: (@Sendable (String) -> Void)? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil,
        onStage: (@Sendable (TranscribeStage) -> Void)? = nil,
        onPreparing: (@Sendable (Double) -> Void)? = nil,
        onWorkProfile: (@Sendable (VoicedProfile) -> Void)? = nil,
        onLines: (@Sendable ([LiveLine]) -> Void)? = nil
    ) {
        self.onPartial = onPartial
        self.onProgress = onProgress
        self.onStage = onStage
        self.onPreparing = onPreparing
        self.onWorkProfile = onWorkProfile
        self.onLines = onLines
    }

    public var observesNothing: Bool {
        onPartial == nil && onProgress == nil && onStage == nil && onLines == nil
    }
}

public protocol Transcriber: Sendable {
    static var engineID: EngineID { get }
    static var capabilities: EngineCapabilities { get }

    func load(model: String) async throws
    func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript

    func unload() async
    func loadedModelName() async -> String?

    /// Aborts any in-flight `transcribe` call. Engines that can interrupt their underlying
    /// pipeline implement this; the default is a no-op since `Task.cancel()` already covers
    /// engines whose work is cooperative.
    func cancelInFlight() async
}

public extension Transcriber {
    func cancelInFlight() async {}

    func transcribe(url: URL, options: TranscriptionOptions) async throws -> Transcript {
        try await transcribe(url: url, options: options, handlers: TranscribeHandlers())
    }
}
