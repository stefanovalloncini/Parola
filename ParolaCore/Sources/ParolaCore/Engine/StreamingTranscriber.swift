import Foundation
import os

public protocol StreamingTranscriber: Sendable {
    func start(
        options: TranscriptionOptions,
        speakerLabeler: (any StreamingSpeakerLabeler)?,
        downloadProgress: (@Sendable (Double) -> Void)?
    ) async throws -> AsyncStream<StreamingEvent>
    func stop() async
    /// Releases the mic without waiting for the tail decode; ``stop()`` finishes the take after it.
    func stopCapturing() async
    /// Pauses or resumes the running take; a no-op before capture has launched.
    func setPaused(_ paused: Bool) async
    /// Ends the take without its final decode and deletes any audio it kept: nothing is saved and
    /// no `.finished` arrives.
    func cancel() async
    /// Written from the capture thread as buffers arrive; a meter reads it when it draws.
    var levelMeter: LevelMeter { get }
    /// How far the session is behind the audio it heard, and whether it dropped any.
    var backlog: LiveBacklog { get }
    /// The take's on-disk audio, when the transcriber persists one: the in-flight file
    /// while recording, or the file a failure left behind.
    func recordingAudioURL() async -> URL?
    /// True once a stopped take's audio file had a write fail: the file ends early, the transcript doesn't.
    func audioWasCutShort() async -> Bool
    /// Brings a capture the system stopped, as a sleep does, back up in place with the take's words and audio kept; one that has not started, or has stopped, does nothing.
    func restartCapture() async throws
    /// Moves a microphone take's capture onto the input `deviceUID` names, nil for the system default, with its words and
    /// audio kept; anything else answers `.unavailable`.
    func switchInput(to deviceUID: String?) async -> MicSwitchOutcome
    /// Calls `handler` each time the microphone brought itself back on another input or after a stall; set before `start`.
    func whenInputChanges(_ handler: @escaping @Sendable (MicInputChange) -> Void) async
    /// Calls `handler` once, with the reason, when the take's audio file stops taking writes; the take runs on and keeps what landed.
    /// Set before `start`; a transcriber that keeps no file never calls it.
    func whenWriteFails(_ handler: @escaping @Sendable (String) -> Void) async
    /// Calls `handler` when the model's download fails and the take records on without it; `start` throws the failure once the take is stopped.
    /// Set before `start`.
    func whenDownloadFails(_ handler: @escaping @Sendable () -> Void) async
    /// Asked once the take records, before its model is fetched. After a no the take that keeps its audio records on without words
    /// and finishes with no model name. Set before `start`.
    func askBeforeModel(_ mayFetch: @escaping @Sendable () async -> Bool) async
}

/// A start that ended before anything was decoded, because the capture never came up or its permission was refused; `text` is the sentence a `.failed` event carries.
public struct StreamingCaptureFailed: LocalizedError, Equatable, Sendable {
    public let text: String

    public init(text: String) {
        self.text = text
    }

    public var errorDescription: String? { text }
}

public extension StreamingTranscriber {
    func recordingAudioURL() async -> URL? { nil }
    func audioWasCutShort() async -> Bool { false }
    var levelMeter: LevelMeter { LevelMeter() }
    var backlog: LiveBacklog { LiveBacklog() }
    func setPaused(_ paused: Bool) async {}
    func stopCapturing() async {}
    func restartCapture() async throws {}
    func switchInput(to deviceUID: String?) async -> MicSwitchOutcome { .unavailable }
    func whenInputChanges(_ handler: @escaping @Sendable (MicInputChange) -> Void) async {}
    func whenWriteFails(_ handler: @escaping @Sendable (String) -> Void) async {}
    func whenDownloadFails(_ handler: @escaping @Sendable () -> Void) async {}
    func askBeforeModel(_ mayFetch: @escaping @Sendable () async -> Bool) async {}
}

public enum StreamingTranscriberFactory {
    private static let offlineAppleSpeech = OSAllocatedUnfairLock(initialState: false)

    /// Test seam: Apple Speech captions get a backend that fails every start, so a test never reaches the speech service.
    public static func useOfflineAppleSpeechCaptions(_ on: Bool) {
        offlineAppleSpeech.withLock { $0 = on }
    }

    public static func make(
        modelStore: ModelStore = .shared,
        clock: any Clock<Duration> = ContinuousClock(),
        deviceUID: String? = nil,
        source: CaptionSource? = nil,
        persistAudio: Bool = false,
        waitsForModelOnStop: Bool = false,
        purpose: StreamingPurpose = .take,
        model: String? = nil,
        decodeSerializer: DecodeSerializer? = nil,
        captureMute: CaptureMute? = nil,
        wholeMacTap: Bool = false
    ) -> any StreamingTranscriber {
        let source = source ?? .microphone(deviceUID: deviceUID)
        if let response = MockStreamingTranscriberRegistry.shared.resolve() {
            MockStreamingTranscriberRegistry.shared.recordMade(source: source)
            return MockStreamingTranscriber(response: response, clock: clock, source: source)
        }
        if purpose == .captions, ModelCatalog.variant(id: model ?? ModelCatalog.fallbackModelID)?.engineID == .appleSpeech {
            return AppleSpeechCaptionSession(
                source: source, backend: offlineAppleSpeech.withLock { $0 } ? .offline : .live, wholeMacTap: wholeMacTap
            )
        }
        return StreamingTranscriptionSession(
            modelStore: modelStore, persistAudio: persistAudio, source: source, waitsForModelOnStop: waitsForModelOnStop,
            purpose: purpose, decodeSerializer: decodeSerializer, captureMute: captureMute, wholeMacTap: wholeMacTap
        )
    }

    /// A live session for a take, listening to the take's own audio through `feed` instead of opening a capture of its own.
    public static func make(
        feed: LiveTakeFeed,
        source: CaptionSource,
        model: String?,
        modelStore: ModelStore = .shared,
        clock: any Clock<Duration> = ContinuousClock(),
        decodeSerializer: DecodeSerializer? = nil
    ) -> any StreamingTranscriber {
        if let response = MockStreamingTranscriberRegistry.shared.resolve() {
            MockStreamingTranscriberRegistry.shared.recordMade(source: source)
            return MockStreamingTranscriber(response: response, clock: clock, source: source)
        }
        if ModelCatalog.variant(id: model ?? ModelCatalog.fallbackModelID)?.engineID == .appleSpeech {
            return AppleSpeechCaptionSession(
                source: source, backend: offlineAppleSpeech.withLock { $0 } ? .offline : .live,
                capture: { _ in .fed(by: feed) }, clock: clock
            )
        }
        return StreamingTranscriptionSession(
            modelStore: modelStore, source: source, purpose: .captions, modelCache: .shared,
            decodeSlot: decodeSerializer?.slot, capture: { _ in .fed(by: feed) }, clock: clock
        )
    }

    /// Loads the model into the shared streaming cache so the next session start skips the load;
    /// it unloads again after the cache's idle timeout unless a session borrows it.
    /// Opportunistic: no-ops when a mock transcriber is installed or the model isn't downloaded,
    /// and swallows load failures.
    public static func prewarm(modelName: String, modelStore: ModelStore = .shared) async {
        guard MockStreamingTranscriberRegistry.shared.resolve() == nil else { return }
        guard modelStore.isInstalled(modelName) else { return }
        await StreamingModelCache.shared.warm(modelName, store: modelStore)
    }

    /// Unloads every streaming model no running session holds.
    public static func releaseIdleModels() async {
        await StreamingModelCache.shared.unloadUnleased()
    }

    /// Drops the model from the streaming cache, or, while running sessions hold it, once the last of them ends.
    public static func evict(modelName: String) async {
        await StreamingModelCache.shared.evictWhenReleased(modelName)
    }

    public static func residentModelNames() async -> [String] {
        await StreamingModelCache.shared.residentModelNames()
    }

    /// How long a model nothing holds stays loaded, nil until the app quits; the Models setting and a test sandbox set it.
    public static func setIdleTimeout(_ timeout: Duration?) async {
        await StreamingModelCache.shared.setIdleTimeout(timeout)
    }

    /// Where live text and dictation models run from the next load on; a model in use keeps running until its session lets go.
    public static func setComputeUnits(_ units: LiveComputeUnits) async {
        await StreamingModelCache.shared.setComputeUnits(units)
    }
}
