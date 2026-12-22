import Foundation
import os

/// Audio source that captures live input (microphone or system audio) into a
/// temporary file. Distinct from ``AudioSource`` in that it can be started
/// independently of ``prepare()`` and keeps a ``LevelMeter`` current while recording.
///
/// Adopted by ``MicAudioSource``, ``SystemAudioSource``, and the test-mode
/// ``FixtureAudioSource``. The agent platform's mock audio command swaps real
/// sources for fixtures via ``MockAudioSourceRegistry``.
public protocol LiveAudioSource: AudioSource {
    func start() async throws
    /// Written by the capture as buffers arrive; a meter reads it when it draws.
    var levelMeter: LevelMeter { get }
    /// The file this source is capturing into, once known — lets the app checkpoint
    /// an in-flight take for crash recovery. `nil` for sources that don't record to disk.
    func inFlightURL() async -> URL?
    /// Pausing stops new audio landing in the file without ending the capture; a paused
    /// stretch is absent when it resumes.
    func setPaused(_ paused: Bool) async
    /// Calls `handler` once if the capture ends by itself, before anyone stops it; what it wrote stays in the file.
    /// A source that can't tell never calls it.
    func whenCaptureEnds(_ handler: @escaping @Sendable () -> Void) async
    /// Brings a capture the system stopped, as a sleep does, back up in place; the file and the meter stay. A source that doesn't run on the audio engine does nothing.
    func restartCapture() async throws
    /// Moves a microphone capture onto the input `deviceUID` names, nil for the system default, keeping its file and its
    /// timeline. A source that can't move inputs answers `.unavailable`.
    func switchInput(to deviceUID: String?) async -> MicSwitchOutcome
    /// Calls `handler` each time the capture brought itself back on another input or after a stall, once audio flows again.
    /// A source that can't tell never calls it.
    func whenInputChanges(_ handler: @escaping @Sendable (MicInputChange) -> Void) async
    /// Hands `tee` a copy of each chunk after it is written to the file. Never while paused, never after a write failed,
    /// and never for a chunk whose write threw. Works before or after `start()`; nil removes it.
    func setTee(_ tee: (@Sendable ([Float]) -> Void)?) async
    /// Calls `handler` once, with the reason, when the capture's file stops taking writes; the capture runs on and keeps what landed.
    /// A source that can't tell never calls it.
    func whenWriteFails(_ handler: @escaping @Sendable (String) -> Void) async
}

public extension LiveAudioSource {
    func inFlightURL() async -> URL? { nil }
    var levelMeter: LevelMeter { LevelMeter() }
    func setPaused(_ paused: Bool) async {}
    func whenCaptureEnds(_ handler: @escaping @Sendable () -> Void) async {}
    func restartCapture() async throws {}
    func switchInput(to deviceUID: String?) async -> MicSwitchOutcome { .unavailable }
    func whenInputChanges(_ handler: @escaping @Sendable (MicInputChange) -> Void) async {}
    func setTee(_ tee: (@Sendable ([Float]) -> Void)?) async {}
    func whenWriteFails(_ handler: @escaping @Sendable (String) -> Void) async {}
}

struct UnmockedMicrophone: LiveAudioSource {
    static let reason = "no mock microphone: MockAudioSourceRegistry has no .mic fixture and the test set no capture override"

    func start() async throws { throw ParolaError.captureUnavailable(Self.reason) }
    func prepare() async throws -> URL { throw ParolaError.captureUnavailable(Self.reason) }
    func cancel() async {}
}

public enum LiveAudioSourceFactory {
    private static let refusesRealMicrophone = OSAllocatedUnfairLock(initialState: false)

    /// Test seam: with no fixture installed the microphone is a source that fails every start, so a test never reaches CoreAudio.
    public static func refuseRealMicrophone(_ on: Bool) {
        refusesRealMicrophone.withLock { $0 = on }
    }

    private static let refusesRealSystemAudio = OSAllocatedUnfairLock(initialState: false)
    static let unmockedSystemAudio = "no mock system audio: MockAudioSourceRegistry has no .system fixture and the test set no capture override"

    /// Test seam: no tap, screen capture or consent probe opens, so with no fixture installed a test never reaches the Mac's audio.
    public static func refuseRealSystemAudio(_ on: Bool) {
        refusesRealSystemAudio.withLock { $0 = on }
    }

    /// Asked by everything that opens the Mac's audio, right before it does.
    static func requireRealSystemAudio() throws {
        guard refusesRealSystemAudio.withLock({ $0 }) else { return }
        throw ParolaError.captureUnavailable(unmockedSystemAudio)
    }

    public static func makeMicrophone(
        deviceUID: String? = nil,
        clock: any Clock<Duration> = ContinuousClock(),
        filePrefix: String = "parola-mic",
        captureMute: CaptureMute? = nil
    ) async -> any LiveAudioSource {
        if let fixtureURL = await MockAudioSourceRegistry.shared.resolve(for: .mic) {
            return FixtureAudioSource.make(fixtureURL: fixtureURL, clock: clock)
        }
        if refusesRealMicrophone.withLock({ $0 }) { return UnmockedMicrophone() }
        return MicAudioSource(deviceUID: deviceUID, filePrefix: filePrefix, captureMute: captureMute)
    }

    #if os(macOS)
    /// `wholeMacTap` records the whole Mac through a tap, as `WholeMacTap` says; `permissions` then answers for System Audio Recording.
    @available(macOS 13.0, *)
    public static func makeSystem(
        targetBundleIDs: Set<String> = [],
        clock: any Clock<Duration> = ContinuousClock(),
        wholeMacTap: Bool = false,
        permissions: CapturePermissionCheck = .live
    ) async -> any LiveAudioSource {
        if let fixtureURL = await MockAudioSourceRegistry.shared.resolve(for: .system) {
            return FixtureAudioSource.make(fixtureURL: fixtureURL, clock: clock)
        }
        return makeSystem(targetBundleIDs: targetBundleIDs, wholeMacTap: wholeMacTap, permissions: permissions) { targets in
            guard #available(macOS 14.2, *) else { return [] }
            return ProcessTapAudioSource.audioProcessObjects(matching: targets)
        }
    }

    /// Named apps always get a tap, one that waits for their first audio process when they have none yet; only no apps records the whole Mac.
    @available(macOS 13.0, *)
    static func makeSystem(
        targetBundleIDs: Set<String>, wholeMacTap: Bool = false, permissions: CapturePermissionCheck = .live,
        processObjects: (Set<String>) -> [UInt32]
    ) -> any LiveAudioSource {
        if #available(macOS 14.2, *), !targetBundleIDs.isEmpty {
            return ProcessTapAudioSource(processObjects: processObjects(targetBundleIDs))
        }
        if wholeMacTap { return SystemMixAudioSource(permissions: permissions) }
        return SystemAudioSource()
    }
    #endif
}
