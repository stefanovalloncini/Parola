import Foundation
import ParolaCore

public enum HotkeyEvent: Sendable {
    case press
    case release
    /// The key behind the last press went on to join another key or a click, so that press doesn't count; no release follows.
    case cancel
}

public protocol HotkeyMonitor: AnyObject, Sendable {
    /// Begins listening for the configured hotkey. Replaces any previously installed handler.
    /// Implementations must release the prior closure to avoid leaks when `start` is called
    /// repeatedly (e.g. on settings changes).
    func start(handler: @escaping @Sendable (HotkeyEvent) -> Void) async
    /// Like ``start(handler:)``, with the time each event happened. A monitor that sends an event after the fact stamps it with when the key moved.
    func startTimed(_ handler: @escaping @Sendable (HotkeyEvent, Date) -> Void) async
    /// Stops listening and releases the installed handler.
    func stop() async
}

public extension HotkeyMonitor {
    func startTimed(_ handler: @escaping @Sendable (HotkeyEvent, Date) -> Void) async {
        await start { handler($0, Date()) }
    }
}

public protocol TextInserter: Sendable {
    /// Inserts text into the frontmost app's focused control. Implementations that
    /// cannot reach the target should leave the text on the general pasteboard,
    /// then throw an error whose description tells the user how to recover.
    func insert(_ text: String) async throws
    /// The text `insert` puts in the app for `text`, as History keeps it: the same unless the inserter drops part of it.
    func textAsInserted(_ text: String) -> String
}

public extension TextInserter {
    func textAsInserted(_ text: String) -> String { text }
}

/// A take whose capture has stopped. Finalizing it may run while the next take records.
public struct DictationTake: Sendable {
    public let finalize: @Sendable () async throws -> String
    public let discard: @Sendable () async -> Void
    /// Called once after `finalize`: the audio the take kept (the caller owns the file from then on), its model and its language.
    public let details: @Sendable () async -> DictationTakeDetails

    public init(
        finalize: @escaping @Sendable () async throws -> String,
        discard: @escaping @Sendable () async -> Void = {},
        details: @escaping @Sendable () async -> DictationTakeDetails = { DictationTakeDetails() }
    ) {
        self.finalize = finalize
        self.discard = discard
        self.details = details
    }
}

public protocol DictationRecorder: Sendable {
    /// Starts recording from the mic. Subsequent `start` calls before `stop` are a no-op.
    func start() async throws
    /// Starts a take with the settings read at the press.
    func start(configuration: DictationPipelineConfiguration) async throws
    /// Stops recording and releases the mic at once; the returned take transcribes what was captured.
    func stopCapture() async throws -> DictationTake
    /// Stops recording and transcribes the captured audio. Returns the transcript text.
    func stopAndTranscribe() async throws -> String
    /// Stops recording and throws the captured audio away. Must not transcribe (or download
    /// a model): it runs on abort paths that only need the mic released promptly.
    func stopAndDiscard() async
    /// The meter the take in progress writes as buffers arrive; nil while nothing records.
    func levelMeter() async -> LevelMeter?
    /// Emits partial transcription text as the recorder receives confidence-rising guesses.
    /// May emit nothing for non-streaming backends.
    func partials() async -> AsyncStream<String>
    /// Calls `handler` with the reason if the take in progress ends by itself, as when its microphone is gone; the coordinator
    /// then finishes it as a stop. Set before `start`. A recorder that can't tell never calls it.
    func whenTakeEnds(_ handler: @escaping @Sendable (String) -> Void) async
}

public extension DictationRecorder {
    func whenTakeEnds(_ handler: @escaping @Sendable (String) -> Void) async {}

    func start(configuration: DictationPipelineConfiguration) async throws {
        try await start()
    }
    /// Transcribes before returning, so it can't release the mic at once; a recorder that can split the stop from the decode should implement `stopCapture()`.
    func stopCapture() async throws -> DictationTake {
        let text = try await stopAndTranscribe()
        return DictationTake(finalize: { text })
    }
    func stopAndDiscard() async {
        _ = try? await stopAndTranscribe()
    }
    func levelMeter() async -> LevelMeter? { nil }
    func partials() async -> AsyncStream<String> {
        AsyncStream { $0.finish() }
    }
}
