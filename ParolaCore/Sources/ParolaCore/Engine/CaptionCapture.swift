import Foundation
import os
@preconcurrency import WhisperKit
#if os(macOS)
import CoreAudio
import CoreGraphics
#endif

/// A failure whose text is already the sentence to show, so a `.failed` event carries it unchanged.
struct CaptionCaptureError: LocalizedError, Equatable {
    var text: String
    var errorDescription: String? { text }
}

/// What a caption session listens to; tests stand in for the hardware.
struct CaptionCapture: Sendable {
    var requestPermission: @Sendable () async -> Bool
    /// What `.failed` says when `requestPermission` answers no.
    var deniedText: String
    var start: @Sendable (_ onBuffer: @escaping @Sendable ([Float]) -> Void) async throws -> Void
    /// Safe to call after `start` ended or failed; while it runs, the loop calls `interruptStart` instead.
    var stop: @Sendable () -> Void
    /// What a stop does while `start` is still running, when the capture can be cut short then; nil leaves the start to finish first.
    var interruptStart: (@Sendable () -> Void)?
    /// Registers the handler called with the sentence to show if the capture ends by itself; set before `start`, never called after `stop`.
    var whenEnded: (@Sendable (_ handler: @escaping @Sendable (String) -> Void) -> Void)?
    /// Brings a running capture back up in place on the input there is now; nil restarts it with `stop` and `start`.
    var restart: (@Sendable () async throws -> Void)?
    /// Registers the handler told when the capture brought itself back on another input; set before `start`.
    var whenInputChanges: (@Sendable (_ handler: @escaping @Sendable (MicInputChange) -> Void) -> Void)?
    /// Pauses the capture with its take, so it never restarts an input in a pause, as across a sleep; works before `start`.
    var setPaused: (@Sendable (Bool) async -> Void)?
    /// It listens to a take that keeps its own audio, so what no decode wrote is transcribed after Stop.
    var isFedByTake = false
    /// Moves a running microphone capture onto another input; nil for a capture that can't.
    var switchInput: (@Sendable (_ deviceUID: String?) async -> MicSwitchOutcome)?

    /// The device is looked up from its UID at each start, since an `AudioDeviceID` can change across a sleep.
    static func microphone(deviceUID: String?, mute: CaptureMute? = nil) -> CaptionCapture {
        #if os(macOS)
        microphone(requestPermission: { await AudioProcessor.requestRecordPermission() }) { sink in
            MicAudioSource(deviceUID: deviceUID, samples: sink, captureMute: mute)
        }
        #else
        // Capture must not share the cached kit's AudioProcessor: its AVAudioEngine and sample
        // buffer are per-recording state, and another session could be borrowing the same kit.
        nonisolated(unsafe) let processor = AudioProcessor()
        return CaptionCapture(
            requestPermission: { await AudioProcessor.requestRecordPermission() },
            deniedText: FixedFailureText.microphoneNotStarted,
            start: { onBuffer in
                let deviceID = StreamingTranscriptionSession.resolveInputDeviceID(uid: deviceUID)
                processor.audioSamples = []
                processor.audioEnergy = []
                processor.audioBufferCallback = { [weak processor = processor] buffer in
                    onBuffer(mute?.silenced(buffer) ?? buffer)
                    // Runs on the tap thread, serialized with processBuffer's appends, so this purge can't race them.
                    processor?.purgeAudioSamples(keepingLast: 1)
                }
                // Not startRecordingLive: it sets the audio session again without the mixing the app asked for, which stops other apps' music.
                processor.audioEngine = try processor.setupEngine(inputDeviceID: deviceID)
            },
            stop: { processor.stopRecording() },
            interruptStart: nil
        )
        #endif
    }

    #if os(macOS)
    /// The Mac's microphone runs on `MicAudioSource`, as file takes and a meeting's own track do, so all of them check the input the same way before they tap it.
    static func microphone(
        requestPermission: @escaping @Sendable () async -> Bool,
        source makeSource: @escaping @Sendable (_ sink: @escaping @Sendable ([Float]) -> Void) -> any LiveAudioSource
    ) -> CaptionCapture {
        let run = ExternalRun()
        return CaptionCapture(
            requestPermission: requestPermission,
            deniedText: FixedFailureText.microphoneNotStarted,
            start: { onBuffer in
                let chunker = SampleRechunker(size: WhisperKit.sampleRate / 10, downstream: onBuffer)
                let source = makeSource { chunker.append($0) }
                guard run.adopt(source: source, chunker: chunker) else { return }
                await source.whenCaptureEnds(run.endReporter { FixedFailureText.microphoneStoppedSending })
                await source.whenInputChanges { run.inputChanged($0) }
                if run.isPaused { await source.setPaused(true) }
                try await source.start(within: MicDeadline.start)
                if run.isStopped { await source.cancel() }
            },
            stop: { run.stop() },
            interruptStart: { run.stop() },
            whenEnded: { run.onEnded($0) },
            restart: { try await run.source?.restartCapture() },
            whenInputChanges: { run.onInputChange($0) },
            setPaused: { paused in await run.setPaused(paused)?.setPaused(paused) },
            switchInput: { uid in await run.source?.switchInput(to: uid) ?? .unavailable }
        )
    }
    #endif

    /// A capture that listens to a take's own audio: the take already holds the permission and watches its own capture.
    static func fed(by feed: LiveTakeFeed) -> CaptionCapture {
        CaptionCapture(
            requestPermission: { true },
            deniedText: "",
            start: { onBuffer in feed.attach(onBuffer) },
            stop: { feed.detach() },
            interruptStart: nil,
            isFedByTake: true
        )
    }

    static func live(
        _ source: CaptionSource, clock: any Clock<Duration>, mute: CaptureMute? = nil, wholeMacTap: Bool = false
    ) -> CaptionCapture {
        #if os(macOS)
        switch source {
        case .microphone(let uid):
            return microphone(deviceUID: uid, mute: mute)
        case .systemAudio, .app:
            return external(source, environment: .live(clock: clock, wholeMacTap: wholeMacTap))
        }
        #else
        return microphone(deviceUID: nil, mute: mute)
        #endif
    }
}

#if os(macOS)

/// Whether macOS will let Parola capture, read before anything starts so a refusal never parks a capture.
public struct CapturePermissionCheck: Sendable {
    var screenRecordingGranted: @Sendable () -> Bool
    var tapStatus: @Sendable () -> SystemAudioRecordingPermission
    /// Raises the consent dialog and returns once it is answered.
    var probeTapConsent: @Sendable () async -> Void

    public init(
        screenRecordingGranted: @escaping @Sendable () -> Bool,
        tapStatus: @escaping @Sendable () -> SystemAudioRecordingPermission,
        probeTapConsent: @escaping @Sendable () async -> Void
    ) {
        self.screenRecordingGranted = screenRecordingGranted
        self.tapStatus = tapStatus
        self.probeTapConsent = probeTapConsent
    }

    /// The permissions as macOS answers them, asking with its own dialog.
    public static let live = CapturePermissionCheck(
        screenRecordingGranted: { CGPreflightScreenCaptureAccess() },
        tapStatus: { SystemAudioRecordingPermission.current() },
        probeTapConsent: {
            if #available(macOS 14.2, *) { await SystemAudioRecordingPermission.triggerConsentPrompt() }
        }
    )

    /// Whether a process tap may start: yes when System Audio Recording is granted, no when denied, and when undetermined the consent dialog decides.
    public func tapAllowed() async -> Bool {
        switch tapStatus() {
        case .granted: return true
        case .denied: return false
        case .undetermined:
            await probeTapConsent()
            return tapStatus() != .denied
        }
    }
}

struct CaptionCaptureEnvironment: Sendable {
    var permissions: CapturePermissionCheck
    var fixtureURL: @Sendable () async -> URL?
    var processObjects: @Sendable (_ bundleID: String) -> [AudioObjectID]
    var makeSystemSource: @Sendable (_ sink: @escaping @Sendable ([Float]) -> Void) -> any LiveAudioSource
    var makeTapSource: @Sendable (_ objects: [AudioObjectID], _ sink: @escaping @Sendable ([Float]) -> Void) throws -> any TargetsGoneReporting
    var startTimeout: Duration
    var clock: any Clock<Duration>
    var isRunningOutput: @Sendable (_ processObject: UInt32) -> Bool = { _ in false }
    /// How long the process list gets to settle after a watched process leaves, before the app reads as quit or as still there.
    var endSettle: Duration = .seconds(1)
    /// The whole Mac is tapped, so System Audio Recording decides for it rather than Screen Recording.
    var wholeMacTap = false

    static func live(clock: any Clock<Duration>, wholeMacTap: Bool = false) -> CaptionCaptureEnvironment {
        CaptionCaptureEnvironment(
            permissions: .live,
            fixtureURL: { await MockAudioSourceRegistry.shared.resolve(for: .system) },
            processObjects: { bundleID in
                guard #available(macOS 14.2, *) else { return [] }
                return ProcessTapAudioSource.audioProcessObjects(matching: [bundleID])
            },
            makeSystemSource: { sink in
                if wholeMacTap { return SystemMixAudioSource(samples: sink) }
                return SystemAudioSource(samples: sink)
            },
            makeTapSource: { objects, sink in
                guard #available(macOS 14.2, *) else { throw ParolaError.captureUnavailable("app audio needs macOS 14.2") }
                return ProcessTapAudioSource(processObjects: objects, samples: sink)
            },
            startTimeout: .seconds(15),
            clock: clock,
            isRunningOutput: { object in
                guard #available(macOS 14.2, *) else { return false }
                return ProcessTapAudioSource.isRunningOutput(object)
            },
            wholeMacTap: wholeMacTap
        )
    }
}

extension CaptionCapture {
    /// System audio (ScreenCaptureKit, or a tap of the whole Mac) or one app (a process tap), refused or failed with a sentence that names the source.
    static func external(_ source: CaptionSource, environment env: CaptionCaptureEnvironment) -> CaptionCapture {
        let run = ExternalRun()
        let bundleID: String? = if case .app(let id) = source { id } else { nil }
        let fixtureEndText = bundleID.map(FixedFailureText.appQuit) ?? FixedFailureText.systemAudioStopped
        let deniedText = bundleID != nil ? FixedFailureText.appAudioNotAllowed
            : env.wholeMacTap ? FixedFailureText.systemAudioRecordingNotAllowed : FixedFailureText.systemAudioNotAllowed
        return CaptionCapture(
            requestPermission: {
                if let url = await env.fixtureURL() {
                    run.useFixture(url)
                    return true
                }
                return bundleID == nil && !env.wholeMacTap ? env.permissions.screenRecordingGranted() : await env.permissions.tapAllowed()
            },
            deniedText: deniedText,
            start: { onBuffer in
                if let url = run.fixtureURL {
                    let fixture = try FixtureCapture(fixtureURL: url, clock: env.clock)
                    guard run.adopt(fixture: fixture) else { return }
                    fixture.start(onBuffer: onBuffer, onEnd: run.endReporter { fixtureEndText })
                    return
                }
                let chunker = SampleRechunker(size: WhisperKit.sampleRate / 10, downstream: onBuffer)
                let sink: @Sendable ([Float]) -> Void = { chunker.append($0) }
                let live: any LiveAudioSource
                var tap: (any TargetsGoneReporting)?
                if let bundleID {
                    let objects = env.processObjects(bundleID)
                    guard !objects.isEmpty else {
                        throw CaptionCaptureError(text: FixedFailureText.appNotPlayingAudio(bundleID))
                    }
                    let made = try env.makeTapSource(objects, sink)
                    tap = made
                    live = made
                } else {
                    live = env.makeSystemSource(sink)
                }
                guard run.adopt(source: live, chunker: chunker) else {
                    await live.cancel()
                    return
                }
                if let tap, let bundleID {
                    await tap.followArrivals { env.processObjects(bundleID) }
                    await tap.whenTargetsGone(run.tapEndReporter(tap, bundleID: bundleID, environment: env))
                } else {
                    await live.whenCaptureEnds(run.endReporter { FixedFailureText.systemAudioStopped })
                }
                try await Self.boundedStart(of: live, run: run, deniedText: deniedText, environment: env)
                if run.isStopped { await live.cancel() }
            },
            stop: { run.stop() },
            interruptStart: { run.stop() },
            whenEnded: { run.onEnded($0) }
        )
    }

    private enum StartResult: Sendable {
        case up, failed(any Error), stopped, timedOut
    }

    /// Waits for the source to come up, for a stop, or for the deadline, whichever is first; a start that ignores all three is left behind and cancelled.
    private static func boundedStart(
        of source: any LiveAudioSource, run: ExternalRun, deniedText: String, environment env: CaptionCaptureEnvironment
    ) async throws {
        let result: StartResult = await withCheckedContinuation { continuation in
            let claimed = OSAllocatedUnfairLock(initialState: false)
            let timer = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
            @Sendable func finish(_ outcome: StartResult) {
                guard claimed.withLock({ taken in
                    defer { taken = true }
                    return !taken
                }) else { return }
                timer.withLock { $0?.cancel() }
                continuation.resume(returning: outcome)
            }
            timer.withLock {
                $0 = Task {
                    guard (try? await env.clock.sleep(for: env.startTimeout)) != nil else { return }
                    finish(.timedOut)
                }
            }
            Task {
                do {
                    try await source.start()
                    finish(.up)
                } catch {
                    finish(.failed(error))
                }
            }
            run.whenStopped { finish(.stopped) }
        }
        switch result {
        case .up:
            return
        case .stopped:
            Task { await source.cancel() }
        case .failed(let error):
            if error is CancellationError { throw error }
            // A refused Screen Recording prompt surfaces as an opaque ScreenCaptureKit error.
            if !(error is CaptionCaptureError), !env.permissions.screenRecordingGranted(), source is SystemAudioSource {
                throw CaptionCaptureError(text: deniedText)
            }
            throw error
        case .timedOut:
            Task { await source.cancel() }
            throw CaptionCaptureError(text: deniedText)
        }
    }
}

/// Regroups a capture's callback-sized buffers into the 100 ms ones the loop's voice detection counts in.
/// One caption run's capture handles; `stop()` may arrive before, during or after `start`.
private final class ExternalRun: Sendable {
    private struct State {
        var fixtureURL: URL?
        var fixture: FixtureCapture?
        var source: (any LiveAudioSource)?
        var chunker: SampleRechunker?
        var stopped = false
        var stopWaiters: [@Sendable () -> Void] = []
        var endHandler: (@Sendable (String) -> Void)?
        var pendingEnd: String?
        var settling: Task<Void, Never>?
        var settleToken = 0
        var settleCount = 0
        var ended = false
        var inputHandler: (@Sendable (MicInputChange) -> Void)?
        var paused = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var fixtureURL: URL? { state.withLock { $0.fixtureURL } }
    var isStopped: Bool { state.withLock { $0.stopped } }
    var source: (any LiveAudioSource)? { state.withLock { $0.stopped ? nil : $0.source } }
    var isPaused: Bool { state.withLock { $0.paused } }

    /// Notes the pause for a source not adopted yet, and hands back the one that is, to pause it.
    func setPaused(_ paused: Bool) -> (any LiveAudioSource)? {
        state.withLock { state in
            state.paused = paused
            return state.stopped ? nil : state.source
        }
    }

    func onInputChange(_ handler: @escaping @Sendable (MicInputChange) -> Void) {
        state.withLock { if !$0.stopped { $0.inputHandler = handler } }
    }

    func inputChanged(_ change: MicInputChange) {
        state.withLock { $0.stopped ? nil : $0.inputHandler }?(change)
    }

    func useFixture(_ url: URL) {
        state.withLock { $0.fixtureURL = url }
    }

    /// False when a stop already landed, so the caller starts nothing.
    func adopt(fixture: FixtureCapture) -> Bool {
        state.withLock { state in
            guard !state.stopped else { return false }
            state.fixture = fixture
            return true
        }
    }

    func adopt(source: any LiveAudioSource, chunker: SampleRechunker) -> Bool {
        state.withLock { state in
            guard !state.stopped else { return false }
            state.source = source
            state.chunker = chunker
            return true
        }
    }

    func onEnded(_ handler: @escaping @Sendable (String) -> Void) {
        let pending = state.withLock { state -> String? in
            guard !state.stopped else { return nil }
            guard let pending = state.pendingEnd else {
                state.endHandler = handler
                return nil
            }
            state.pendingEnd = nil
            return pending
        }
        if let pending { handler(pending) }
    }

    /// A callback for a source to hold; it keeps nothing of the run alive.
    func endReporter(_ text: @escaping @Sendable () -> String) -> @Sendable () -> Void {
        { [weak self] in self?.captureEnded(text()) }
    }

    /// A callback for a tap to hold: a departure is settled, and ends the run only if the app quit or stopped playing.
    func tapEndReporter(
        _ tap: any TargetsGoneReporting, bundleID: String, environment env: CaptionCaptureEnvironment
    ) -> @Sendable () -> Void {
        { [weak self] in self?.settleThenEnd(tap, bundleID: bundleID, environment: env) }
    }

    private func settleThenEnd(_ tap: any TargetsGoneReporting, bundleID: String, environment env: CaptionCaptureEnvironment) {
        let probe = TapEnd.Probe(objects: { env.processObjects(bundleID) }, isRunningOutput: env.isRunningOutput)
        state.withLock { state in
            guard !state.stopped, state.settling == nil else { return }
            state.settleCount += 1
            let token = state.settleCount
            state.settleToken = token
            state.settling = Task { [weak self] in
                let again = self?.tapEndReporter(tap, bundleID: bundleID, environment: env)
                let end = await TapEnd.resolve(tap, after: env.endSettle, on: env.clock, probe: probe) { [weak self] in
                    self?.settleOver(token)
                    again?()
                }
                self?.settleOver(token)
                guard let end else { return }
                self?.captureEnded(end == .quit ? FixedFailureText.appQuit(bundleID) : FixedFailureText.appStoppedSending(bundleID))
            }
        }
    }

    private func settleOver(_ token: Int) {
        state.withLock { state in
            guard state.settleToken == token else { return }
            state.settling = nil
        }
    }

    /// Passes `text` to the end handler once, and not at all after a stop.
    func captureEnded(_ text: String) {
        let handler = state.withLock { state -> (@Sendable (String) -> Void)? in
            guard !state.stopped, !state.ended else { return nil }
            state.ended = true
            if state.endHandler == nil { state.pendingEnd = text }
            return state.endHandler
        }
        handler?(text)
    }

    /// Calls `waiter` once the run is stopped, at once if it already is.
    func whenStopped(_ waiter: @escaping @Sendable () -> Void) {
        let stopped = state.withLock { state -> Bool in
            if !state.stopped { state.stopWaiters.append(waiter) }
            return state.stopped
        }
        if stopped { waiter() }
    }

    func stop() {
        let (fixture, source, chunker, waiters) = state.withLock { state in
            state.stopped = true
            state.endHandler = nil
            state.inputHandler = nil
            state.settling?.cancel()
            defer { state.stopWaiters = [] }
            return (state.fixture, state.source, state.chunker, state.stopWaiters)
        }
        chunker?.flush()
        fixture?.stop()
        if let source { Task { await source.cancel() } }
        for waiter in waiters { waiter() }
    }
}

#endif
