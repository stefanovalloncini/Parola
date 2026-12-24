#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation

/// Records everything the Mac plays except Parola's own audio from one Core Audio tap, into 16 kHz mono Float32 WAV or a sink.
/// It needs only System Audio Recording. The take counts from its start whether or not anything plays, and quiet stretches
/// go into the file as silence. `TrackReconnect` decides when the tap is built again; reconnects that all fail end the capture.
@available(macOS 14.2, *)
actor WholeMacTapSource: LiveAudioSource {
    /// Stop waits this long for Core Audio to let the tap go; past it the take finishes without it.
    static let releaseLimit: Duration = .seconds(3)
    /// A first start that fails hands the take to screen capture, so `start()` waits this long for the answer; a device that
    /// takes longer waits for something to play, and goes on in the background.
    static let firstStartLimit: Duration = .seconds(1)
    /// A rebuild waits this long for a device that is still starting, which it is for as long as nothing plays.
    static let startLimit: Duration = .seconds(2)
    /// How often a stretch with no buffers is written out as silence, and how far behind the present that stays, so a buffer
    /// still on its way finds its place free.
    static let quietTick: Duration = .milliseconds(100)
    static let quietMargin: Duration = .milliseconds(200)

    /// How long something plays with none of it arriving before the meter says so. Zeros get longer once the take has had
    /// sound, as a call in which nobody speaks sends them too.
    static let missedLimit: Duration = .seconds(10)
    static let zerosLimit: Duration = .seconds(60)
    static let missedTick: Duration = .seconds(2)

    private struct Missed {
        var beats = 0
        var sounds = 0
        var sendsZeros = false
        var lasted = Duration.zero
    }

    nonisolated let levelMeter: LevelMeter
    private let device: WholeMacTapDevice
    private let watch: TrackReconnect.Watch
    private let sink: (@Sendable ([Float]) -> Void)?
    private let outputURL: URL?
    private let outputFormat: AVAudioFormat
    private let callbackQueue = DispatchQueue(label: "com.parola.whole-mac-tap")
    private let tee = CaptureTee()
    private let pulse = TapPulse()
    private let timeline = HostTimeline()
    private var parts: ProcessTapAudioSource.TapParts?
    private var handler: TapHandler?
    private var track: TrackReconnect?
    private var stopListening: [@Sendable () -> Void] = []
    private var writingQuiet: Task<Void, Never>?
    private var missed = Missed()
    private var watchingMissed: Task<Void, Never>?
    private var starting = false
    private var cancelled = false
    private var discarded = false
    private var isPaused = false
    private var captureFailure: String?
    private var pendingStart: AudioObjectID?
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    /// The tap can't be running, as its start failed or the audio system restarted under it, so no buffers means more than a quiet Mac.
    private var isBroken = false
    private var endHandler: (@Sendable () -> Void)?
    private var endedByItself = false

    init(
        levelMeter: LevelMeter = LevelMeter(), samples sink: (@Sendable ([Float]) -> Void)? = nil,
        device: WholeMacTapDevice = .live, watch: TrackReconnect.Watch = .live
    ) {
        self.levelMeter = levelMeter
        self.sink = sink
        self.device = device
        self.watch = watch
        outputURL = sink == nil ? RecordingScratch.fileURL(prefix: "parola-system") : nil
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false
        ) else {
            fatalError("unreachable: failed to build target audio format")
        }
        outputFormat = format
    }

    func start() async throws {
        guard parts == nil, !starting else { return }
        starting = true
        defer { starting = false }
        let output = outputFormat
        let url = outputURL
        let sink = sink
        let tee = tee
        let built: ProcessTapAudioSource.TapParts
        do {
            built = try await install { try ProcessTapAudioSource.makeWriter(outputFormat: output, outputURL: url, sink: sink, tee: tee) }
        } catch {
            removeDiscardedFile()
            throw error
        }
        guard !cancelled else {
            await release(built)
            await callbackQueue.drain()
            built.handler.writer.close()
            removeDiscardedFile()
            throw CancellationError()
        }
        adopt(built)
        let now = AudioGetCurrentHostTime()
        timeline.begin(at: now)
        if isPaused { timeline.setPaused(true, at: now) }
        // The file counts from here, so the take's clock does too, before any app plays.
        levelMeter.keepTime(from: MicAudioSource.instant(ofHostTime: now))
        levelMeter.record(0)
        startDevice(built)
        await waitForStart(atMost: Self.firstStartLimit)
        guard !cancelled else { throw CancellationError() }
        guard !isBroken else {
            await cancel()
            throw ParolaError.captureUnavailable(FixedFailureText.systemAudioDidNotStart)
        }
        writeQuietStretches()
        watchForMissedSound()
        await watchTrack()
    }

    private func install(writer: @escaping @Sendable () throws -> CaptureFileWriter) async throws -> ProcessTapAudioSource.TapParts {
        let device = device
        let changed: @Sendable () -> Void = { [weak self] in Task { await self?.formatChanged() } }
        let setup = TapSetup(
            outputFormat: outputFormat, queue: callbackQueue, levelMeter: levelMeter, pulse: pulse, timeline: timeline,
            onFormatChange: changed, makeWriter: writer
        )
        // A consent prompt parks the call that makes the IO proc, which must not hold a cooperative thread.
        return try await ProcessTapAudioSource.offCooperativePool {
            let own = device.ownProcesses()
            guard !own.isEmpty else {
                ParolaLog.error(.audioCapture, "could not read Parola's own audio processes, so no system audio tap was built")
                throw ParolaError.captureUnavailable(FixedFailureText.systemAudioDidNotStart)
            }
            let built = try device.install(.allBut(own), setup)
            ParolaLog.notice(.audioCapture, "the system audio tap leaves out Parola's own audio processes", [.count: .int(own.count)])
            return built
        }
    }

    private func adopt(_ built: ProcessTapAudioSource.TapParts) {
        parts = built
        handler = built.handler
        if isPaused { built.handler.setPaused(true) }
    }

    private func formatChanged() async {
        guard !cancelled else { return }
        await track?.poke(.changed)
    }

    /// `AudioDeviceStart` on a tap waits until some tapped app plays, so it gets a thread of its own and the take goes on.
    private func startDevice(_ built: ProcessTapAudioSource.TapParts) {
        pendingStart = built.aggregateID
        let device = device
        let asked = ContinuousClock.now
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let started = device.start(built)
            Task { await self?.startReturned(started, of: built.aggregateID, after: asked.duration(to: .now)) }
        }
    }

    /// A start that returns after a stop or a rebuild is nobody's.
    private func startReturned(_ started: Bool, of aggregate: AudioObjectID, after waited: Duration) {
        guard !cancelled, pendingStart == aggregate else { return }
        pendingStart = nil
        isBroken = !started
        if started { ParolaLog.notice(.audioCapture, "the system audio tap is running", [.elapsed: .duration(waited)]) }
        releaseStartWaiters()
    }

    private func untilStarted() async {
        while pendingStart != nil, !cancelled {
            await withCheckedContinuation { startWaiters.append($0) }
        }
    }

    private func releaseStartWaiters() {
        let waiters = startWaiters
        startWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func waitForStart(atMost limit: Duration = startLimit) async {
        guard pendingStart != nil else { return }
        _ = await AsyncTimeout.run(limit, clock: watch.clock) { await self.untilStarted() }
    }

    private func watchTrack() async {
        guard track == nil, !cancelled else { return }
        let track = TrackReconnect(
            watch: watch, pulse: pulse,
            current: { [weak self] in await self?.signature() },
            whyQuiet: { [weak self] in await self?.whyQuiet() ?? .nothingPlays },
            gaveUp: { [weak self] in await self?.endCapture() },
            reconnect: { [weak self] cause in await self?.bringBack(cause) }
        )
        self.track = track
        stopListening = device.listen { poke in Task { await track.poke(poke) } }
        await track.start(builtOn: signature())
    }

    private func signature() async -> TrackSignature? {
        guard let parts else { return nil }
        let device = device
        return try? await ProcessTapAudioSource.offCooperativePool { device.signature(parts) }
    }

    private func whyQuiet() async -> TrackReconnect.Quiet {
        if isBroken { return .broken }
        return await isAnythingPlaying() ? .stalled : .nothingPlays
    }

    private func isAnythingPlaying() async -> Bool {
        let device = device
        return (try? await ProcessTapAudioSource.offCooperativePool { device.isAnythingPlaying() }) ?? false
    }

    private func watchForMissedSound() {
        let clock = watch.clock
        watchingMissed = Task { [weak self] in
            while (try? await clock.sleep(for: Self.missedTick)) != nil {
                guard let self else { return }
                await self.lookForMissedSound()
            }
        }
    }

    /// Once told, a stretch stays told until sound arrives, nothing plays or the take pauses.
    private func lookForMissedSound() async {
        let last = missed
        missed = Missed(beats: pulse.beats, sounds: pulse.sounds)
        missed.sendsZeros = missed.beats != last.beats
        if !isPaused, missed.sounds == last.sounds, await isAnythingPlaying() {
            missed.lasted = (missed.sendsZeros == last.sendsZeros ? last.lasted : .zero) + Self.missedTick
        }
        guard !cancelled, !endedByItself else { return }
        let limit = missed.sendsZeros && missed.sounds > 0 ? Self.zerosLimit : Self.missedLimit
        levelMeter.setMissesSound(missed.lasted >= limit || levelMeter.missesSound && missed.lasted > .zero)
    }

    /// A new tap takes over the running one's writer, so the take goes on in the same file. The old one stops once the new one
    /// is built, and each wait on Core Audio is bounded; one that won't stop in time is cut off from the file all the same.
    private func bringBack(_ cause: TrackReconnect.Cause) async -> TrackSignature? {
        await waitForStart()
        guard !cancelled, let old = parts, let writer = handler?.writer else { return nil }
        let built: ProcessTapAudioSource.TapParts
        do {
            built = try await install { writer }
        } catch {
            ParolaLog.error(.audioCapture, "could not rebuild the system audio tap", [.stage: .safe(cause), .error: .error(error)])
            if cause == .restarted { isBroken = true }
            return nil
        }
        let device = device
        if !cancelled { await bounded { device.stop(old) } }
        guard !cancelled else {
            await release(built)
            return nil
        }
        callbackQueue.async { old.handler.replaced() }
        adopt(built)
        isBroken = false
        startDevice(built)
        await release(old)
        await waitForStart()
        guard !cancelled, !isBroken else { return nil }
        ParolaLog.notice(.audioCapture, "the system audio tap was built again", [.stage: .safe(cause)])
        return await signature()
    }

    /// Runs a Core Audio call off the pool and waits for it only so long; false when it hadn't returned by then.
    @discardableResult
    private func bounded(_ work: @escaping @Sendable () -> Void) async -> Bool {
        await AsyncTimeout.run(Self.releaseLimit, clock: watch.clock) {
            try? await ProcessTapAudioSource.offCooperativePool(work)
        } != nil
    }

    private func release(_ parts: ProcessTapAudioSource.TapParts) async {
        let device = device
        if await !bounded({ device.release(parts) }) {
            ParolaLog.error(.audioCapture, "the system audio tap did not stop in time; going on without it")
        }
    }

    /// Screen capture sends silence as it sends sound; a tap sends nothing then, so the file, the tee and the meter get it from here.
    private func writeQuietStretches() {
        let clock = watch.clock
        let pulse = pulse
        writingQuiet = Task { [weak self] in
            var seen = pulse.beats
            while (try? await clock.sleep(for: Self.quietTick)) != nil {
                let beats = pulse.beats
                if beats == seen {
                    guard let self else { return }
                    await self.writeQuiet()
                }
                seen = beats
            }
        }
    }

    private func writeQuiet() {
        guard !cancelled, let handler else { return }
        callbackQueue.async {
            handler.writeQuiet(upTo: AudioGetCurrentHostTime() - AudioConvertNanosToHostTime(UInt64(Self.quietMargin / .nanoseconds(1))))
        }
    }

    private func endCapture() async {
        guard !cancelled, !endedByItself else { return }
        ParolaLog.error(.audioCapture, "the system audio tap stopped and could not be brought back")
        endedByItself = true
        writingQuiet?.cancel()
        watchingMissed?.cancel()
        await stopWatching()
        endHandler?()
        endHandler = nil
        guard let parts else { return }
        self.parts = nil
        await release(parts)
    }

    private func stopWatching() async {
        for unsubscribe in stopListening { unsubscribe() }
        stopListening = []
        let watching = track
        track = nil
        await watching?.stop()
    }

    func whenCaptureEnds(_ handler: @escaping @Sendable () -> Void) async {
        if endedByItself {
            handler()
        } else {
            endHandler = handler
        }
    }

    func prepare() async throws -> URL {
        await stop()
        guard let outputURL else { throw ParolaError.captureUnavailable("a sample capture keeps no file") }
        if let captureFailure {
            ParolaLog.error(.audioRecording, "system audio take cut short by a write failure")
            throw CaptureInterrupted(url: outputURL, reason: captureFailure)
        }
        return outputURL
    }

    func inFlightURL() async -> URL? { outputURL }

    func setPaused(_ paused: Bool) async {
        isPaused = paused
        handler?.setPaused(paused)
        timeline.setPaused(paused, at: AudioGetCurrentHostTime())
    }

    func setTee(_ tee: (@Sendable ([Float]) -> Void)?) async {
        self.tee.set(tee)
    }

    func whenWriteFails(_ handler: @escaping @Sendable (String) -> Void) async {
        tee.setWriteFailed(handler)
    }

    func cancel() async {
        discarded = true
        await stop()
        removeDiscardedFile()
    }

    /// A setup still running when cancel() lands creates the file afterwards, so a discarded source removes it again when the setup returns.
    private func removeDiscardedFile() {
        guard discarded, let outputURL else { return }
        try? FileManager.default.removeItem(at: outputURL)
    }

    private func stop() async {
        cancelled = true
        endHandler = nil
        pendingStart = nil
        releaseStartWaiters()
        writingQuiet?.cancel()
        writingQuiet = nil
        watchingMissed?.cancel()
        watchingMissed = nil
        // Taken before the first await, so a second stop that interleaves finds nothing left to close.
        let running = parts
        let stopping = handler
        parts = nil
        handler = nil
        let stoppedAt = AudioGetCurrentHostTime()
        var filledTo: ContinuousClock.Instant?
        defer { levelMeter.reset(endingAt: filledTo) }
        await stopWatching()
        if let running { await release(running) }
        guard let stopping else { return }
        await callbackQueue.drain()
        if !discarded, !endedByItself, let tail = timeline.close(at: stoppedAt) {
            stopping.writer.writeSilence(tail, format: outputFormat)
            filledTo = MicAudioSource.instant(ofHostTime: stoppedAt)
        }
        captureFailure = stopping.failure
        stopping.writer.close()
    }
}

/// What a whole-Mac tap is built with: where it writes, which queue its IO block runs on, and whom it tells when its format moves.
// Unchecked Sendable: every field is immutable or Sendable; AVAudioFormat is immutable once made.
@available(macOS 14.2, *)
struct TapSetup: @unchecked Sendable {
    var outputFormat: AVAudioFormat
    var queue: DispatchQueue
    var levelMeter: LevelMeter
    var pulse: TapPulse
    var timeline: HostTimeline
    var onFormatChange: @Sendable () -> Void
    var makeWriter: @Sendable () throws -> CaptureFileWriter
}

/// The Core Audio calls a whole-Mac tap makes, so tests can stand in for the hardware. Any but `listen` can block its thread.
@available(macOS 14.2, *)
struct WholeMacTapDevice: Sendable {
    typealias Parts = ProcessTapAudioSource.TapParts

    /// Builds the tap, its aggregate device, the IO proc and the format listener, stopped.
    var install: @Sendable (_ scope: TapScope, _ setup: TapSetup) throws -> Parts
    var start: @Sendable (_ parts: Parts) -> Bool
    var stop: @Sendable (_ parts: Parts) -> Void
    /// Stops the device and removes everything `install` made.
    var release: @Sendable (_ parts: Parts) -> Void
    var signature: @Sendable (_ parts: Parts) -> TrackSignature?
    /// The audio processes of Parola itself and of any process macOS holds it responsible for. Parola always has one, as it
    /// talks to Core Audio, so none means they couldn't be read.
    var ownProcesses: @Sendable () -> [AudioObjectID]
    /// Whether any process but Parola's own has an output stream running.
    var isAnythingPlaying: @Sendable () -> Bool
    /// Tells of a new default output device and of a restarted audio system until each returned closure is called.
    var listen: @Sendable (_ poke: @escaping @Sendable (TrackReconnect.Poke) -> Void) -> [@Sendable () -> Void]

    static let live = WholeMacTapDevice(
        install: { scope, setup in
            try ProcessTapAudioSource.installTap(
                scope, outputFormat: setup.outputFormat, queue: setup.queue, levelMeter: setup.levelMeter, pulse: setup.pulse,
                hostTimeline: setup.timeline, onFormatChange: setup.onFormatChange, onFormatRead: setup.onFormatChange,
                writer: setup.makeWriter
            )
        },
        start: { ProcessTapAudioSource.startDevice($0) },
        stop: { AudioDeviceStop($0.aggregateID, $0.ioProcID) },
        release: { ProcessTapAudioSource.tearDown($0) },
        signature: { ProcessTapAudioSource.signature(of: $0.tapID) },
        ownProcesses: { currentOwnProcesses(among: AudioProcessObjectList.current()) },
        isAnythingPlaying: {
            let playing = AudioProcessObjectList.current().filter { AudioProcessObjectList.isRunningOutput($0) == true }
            return currentOwnProcesses(among: playing).count < playing.count
        },
        listen: { ProcessTapAudioSource.listenToOutput($0) }
    )

    private static func currentOwnProcesses(among objects: [AudioObjectID]) -> [AudioObjectID] {
        ownProcesses(among: objects, ownPID: getpid(), pid: AudioProcessObjectList.pid(of:), responsiblePID: ResponsibleProcess.pid(for:))
    }

    static func ownProcesses(
        among objects: [AudioObjectID], ownPID: pid_t, pid: (AudioObjectID) -> pid_t?, responsiblePID: (pid_t) -> pid_t?
    ) -> [AudioObjectID] {
        objects.filter { object in
            guard let processID = pid(object) else { return false }
            return processID == ownPID || responsiblePID(processID) == ownPID
        }
    }
}
#endif
