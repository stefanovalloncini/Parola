import Foundation
import AVFoundation
import os

#if canImport(CoreAudio)
import CoreAudio
#endif

/// Records microphone input to a temporary WAV file (16 kHz mono Float32 — Whisper's expected format), or hands the
/// same samples to a sink. Every microphone capture comes through here, so its input check runs before every tap.
///
/// Lifecycle: `start()` to begin, `prepare()` to stop and return the file URL,
/// or `cancel()` to stop and discard.
public actor MicAudioSource: LiveAudioSource {
    private static let tapChunksPerMinuteAt48kHz = 700
    private static let maxBufferedTapChunks = 3 * tapChunksPerMinuteAt48kHz
    /// Buffers no further apart than this are jitter, not a gap.
    private static let jitter: Duration = .milliseconds(50)
    private var engine: (any MicInputEngine)?
    private let hardware: MicHardware
    /// The input the capture opens: the one it started on, until a switch moves it for the rest of the take.
    private var preferredDeviceUID: String?
    private let filePrefix: String
    private let fileURL: URL?
    private let sink: (@Sendable ([Float]) -> Void)?
    private let captureMute: CaptureMute?
    private let watch: MicWatch?
    /// Restarts build, start and tear down their engines here, so a HAL call that never returns holds this queue, not the actor.
    private let engineQueue = DispatchQueue(label: "app.parola.mic-engine")
    private var session: Session?
    private var outputScratch: AVAudioPCMBuffer?
    private let tee = CaptureTee()
    public nonisolated let levelMeter = LevelMeter()
    private let pulse = TapPulse()
    private var paused = false
    private var stopping = false
    private var ended = false
    private var restarting = false {
        didSet { if !restarting { releaseRestartWaiters() } }
    }
    private var restartWaiters: [CheckedContinuation<Void, Never>] = []
    /// The device and format the engine the capture owns opened on, so a configuration change can be checked against them.
    private var openedSignature: MicInputSignature?
    private var starting = false
    /// The tap gate of the engine the capture owns; a buffer from any other engine never reaches the take.
    private var gate: TapGate?
    /// Counts starts, so a restart that answers after its session was stopped and another started is not adopted into it.
    private var generation = 0
    private var observer: (any NSObjectProtocol)?
    private var watching: Task<Void, Never>?
    private var settling: Task<Void, Never>?
    private var retrying: Task<Void, Never>?
    private var lastPulse = 0
    private var quietTicks = 0
    private var waitingTicks = 0
    private var awaitingFirstBuffer = true
    private var restartsWithoutAudio = 0
    private var sequence: RecoverySequence?
    private var restartWhenResumed = false
    private var pendingNote: MicInputChange?
    private var inputName: String?
    private var endHandler: (@Sendable () -> Void)?
    private var inputHandler: (@Sendable (MicInputChange) -> Void)?
    private var lastWrittenEnd: ContinuousClock.Instant? {
        didSet { asleepAtLastEnd = hardware.asleep() }
    }
    private var asleepAtLastEnd: Duration = .zero
    /// The engine the last written buffer came from; the first buffer of another one is where a restart's gap is filled.
    private var writtenEngine: Int?
    private var engineCount = 0
    /// Each engine's converter, by engine, so a buffer still queued from an engine that gave way converts as its own.
    private var converters: [Int: AVAudioConverter] = [:]
    /// When the last written buffer's last sample was captured, or when it arrived if it carries no capture time, for the mute
    /// of what its converter still held.
    private var lastCapturedEnd: ContinuousClock.Instant?
    /// The host time the last written buffer ended at, nil if it carries none. It stands still while the Mac sleeps, as the take does.
    private var lastHostEnd: UInt64?
    /// Take time between the last written buffer and a pause, which the pause would otherwise cut out of the take.
    private var carriedGap: Duration?
    /// The next buffer is the first since a resume. A tap's buffers don't end where a pause does, so it is lined up with the take's clock.
    private var linesUpNextBuffer = false

    private struct Session {
        var outputURL: URL?
        var outputFormat: AVAudioFormat
        var writer: CaptureFileWriter
        var bufferContinuation: AsyncStream<BufferBox>.Continuation
        var consumerTask: Task<Void, Never>
    }

    private enum Cause: String, LogSafe {
        case inputChanged, stalled, noFirstBuffer

        var logToken: String { rawValue }
    }

    /// What set off a run of restarts, so the note at its end says the right thing however many restarts it took.
    private struct RecoverySequence {
        let cause: Cause
        let name: String?
        /// Audio had flowed since the last start when the run began.
        let heard: Bool
    }

    /// `filePrefix` names the file after its purpose, which is how a sweep tells a take from dictation scratch;
    /// `fileURL`, when given, is the file itself, as for a meeting's microphone track named after its take.
    /// `captureMute`, when given, silences the audio it names before it reaches the file.
    public init(deviceUID: String? = nil, filePrefix: String = "parola-mic", fileURL: URL? = nil, captureMute: CaptureMute? = nil) {
        self.init(
            deviceUID: deviceUID, filePrefix: filePrefix, fileURL: fileURL, sink: nil, captureMute: captureMute, hardware: .live,
            watch: .live
        )
    }

    /// Hands the converted samples to `sink` instead of writing a file, as a live take's or a caption's microphone does; there is nothing to prepare or keep.
    public init(deviceUID: String? = nil, samples sink: @escaping @Sendable ([Float]) -> Void, captureMute: CaptureMute? = nil) {
        self.init(
            deviceUID: deviceUID, filePrefix: "", fileURL: nil, sink: sink, captureMute: captureMute, hardware: .live, watch: .live
        )
    }

    init(
        deviceUID: String?, filePrefix: String, fileURL: URL?, sink: (@Sendable ([Float]) -> Void)?, captureMute: CaptureMute?,
        hardware: MicHardware, watch: MicWatch?
    ) {
        self.watch = watch
        self.preferredDeviceUID = deviceUID
        self.filePrefix = filePrefix
        self.fileURL = fileURL
        self.sink = sink
        self.captureMute = captureMute
        self.hardware = hardware
    }

    public func inFlightURL() async -> URL? { session?.outputURL }

    public func setPaused(_ paused: Bool) async {
        self.paused = paused
        // What the converter still holds was said before the pause, and the resume resets it.
        if paused, let session, let writtenEngine { flushConverter(of: writtenEngine, into: session) }
        session?.writer.setPaused(paused)
        guard !paused else {
            // A pause is a cut in the take, not a gap to fill; what the take ran past the last written buffer before it stays.
            if let last = lastWrittenEnd { carriedGap = (carriedGap ?? .zero) + takeTime(from: last, to: hardware.now()) }
            lastWrittenEnd = nil
            quietTicks = 0
            waitingTicks = 0
            return
        }
        if let carried = carriedGap {
            carriedGap = nil
            lastWrittenEnd = hardware.now() - carried
            linesUpNextBuffer = true
        } else if writtenEngine != nil, ended || restarting {
            // An input that ended, or is still being brought up, misses the take from the resume on.
            lastWrittenEnd = hardware.now()
        }
        for converter in converters.values { converter.reset() }
        guard session != nil, !stopping, !ended, !restarting else { return }
        // An input that changed or died during the pause comes back with the take.
        if restartWhenResumed || engine?.isRunning != true {
            restartWhenResumed = false
            await recover(.inputChanged)
        }
    }

    public func whenCaptureEnds(_ handler: @escaping @Sendable () -> Void) async {
        guard !ended else {
            handler()
            return
        }
        endHandler = handler
    }

    public func whenInputChanges(_ handler: @escaping @Sendable (MicInputChange) -> Void) async {
        inputHandler = handler
    }

    public func setTee(_ tee: (@Sendable ([Float]) -> Void)?) async {
        self.tee.set(tee)
    }

    public func whenWriteFails(_ handler: @escaping @Sendable (String) -> Void) async {
        tee.setWriteFailed(handler)
    }

    /// Opens the input off the actor, like a restart, so a HAL call that never returns holds the engine queue rather than a
    /// thread of the concurrency pool; a cancel or a stop that lands meanwhile leaves nothing open.
    public func start() async throws {
        guard session == nil, !starting, !stopping else { return }

        guard let outFormat = Self.captureFormat() else {
            ParolaLog.fault(.audioCapture, "could not build the capture format")
            throw ParolaError.captureUnavailable("could not create 16 kHz mono Float32 format")
        }

        let url: URL?
        let writer: CaptureFileWriter
        if let sink {
            url = nil
            writer = .forwarding(to: sink)
        } else {
            let file = try fileURL.map { requested in
                try FileManager.default.createDirectory(at: requested.deletingLastPathComponent(), withIntermediateDirectories: true)
                return requested
            } ?? RecordingScratch.fileURL(prefix: filePrefix)
            url = file
            writer = CaptureFileWriter(file: try AVAudioFile(
                forWriting: file,
                settings: outFormat.settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            ), tee: tee)
        }

        generation &+= 1
        let started = generation
        starting = true
        defer { starting = false }
        ended = false
        restarting = false
        restartsWithoutAudio = 0
        sequence = nil
        pendingNote = nil
        lastWrittenEnd = nil
        writtenEngine = nil
        converters = [:]
        lastCapturedEnd = nil
        lastHostEnd = nil
        carriedGap = nil
        linesUpNextBuffer = false
        let (stream, cont) = AsyncStream<BufferBox>.makeStream(
            bufferingPolicy: .bufferingNewest(Self.maxBufferedTapChunks)
        )
        let opened: OpenedInput
        do {
            opened = try await openOffActor(
                writer: writer, continuation: cont, replacing: nil, on: preferredDeviceUID, within: watch?.startLimit ?? MicDeadline.start
            )
        } catch {
            cont.finish()
            if let url { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        guard generation == started, !stopping else {
            ParolaLog.notice(.audioCapture, "a microphone start finished after its cancel; closing it")
            engineQueue.async { opened.abandon() }
            cont.finish()
            if let url { try? FileManager.default.removeItem(at: url) }
            throw CancellationError()
        }
        let consumer = Task { [weak self] in
            for await box in stream {
                await self?.write(box: box)
            }
        }
        session = Session(
            outputURL: url,
            outputFormat: outFormat,
            writer: writer,
            bufferContinuation: cont,
            consumerTask: consumer
        )
        adopt(opened)
        startWatching()
    }

    /// Brings the engine back after the system stopped it, on whatever input is there now; the session's file, writer, stream and consumer stay.
    public func restartCapture() async throws {
        guard session != nil, !ended, !stopping else { return }
        settling?.cancel()
        settling = nil
        retrying?.cancel()
        retrying = nil
        restartWhenResumed = false
        guard !restarting else { return }
        ParolaLog.notice(.audioCapture, "restarting the microphone on request")
        restarting = true
        defer { restarting = false }
        try await restartEngine(on: preferredDeviceUID)
    }

    /// Moves the running capture onto the input `deviceUID` names, nil for the system default, in the same file, and keeps
    /// it there for the rest of the take. The new input gets the restart budget, and counts as up only once its first buffer
    /// arrives; the gap while it switches is written as silence of its real length. When it doesn't come up the capture gets
    /// one try at the input it had, and when that fails too it ends as a capture whose input stopped for good does. A capture
    /// that already ended comes back this way, or stays ended.
    public func switchInput(to deviceUID: String?) async -> MicSwitchOutcome {
        guard let watch, session != nil, !stopping else { return .unavailable }
        while restarting { await untilRestartEnds() }
        guard session != nil, !stopping else { return .unavailable }
        settling?.cancel()
        settling = nil
        retrying?.cancel()
        retrying = nil
        restartWhenResumed = false
        let previous = preferredDeviceUID, previousName = inputName, wasEnded = ended
        ParolaLog.notice(.audioCapture, "switching the microphone", [.running: .flag(!wasEnded)])
        restarting = true
        defer { restarting = false }
        ended = false
        if await bringUp(deviceUID, exact: true, attempts: watch.attempts, watch: watch) {
            preferredDeviceUID = deviceUID
            settleAfterSwitch(revived: wasEnded)
            return .switched(to: inputName)
        }
        guard session != nil, !stopping else { return .unavailable }
        if wasEnded {
            ParolaLog.error(.audioCapture, "the microphone switch found no input; the capture stays ended")
            captureEnded(telling: false)
            return .stopped
        }
        ParolaLog.error(.audioCapture, "the microphone switch failed; going back to the previous input")
        if await bringUp(previous, exact: false, attempts: 1, watch: watch) {
            settleAfterSwitch(revived: false)
            return .keptPrevious(inputName ?? previousName)
        }
        guard session != nil, !stopping else { return .unavailable }
        ParolaLog.error(.audioCapture, "neither microphone came up after a switch")
        captureEnded()
        return .stopped
    }

    /// Opens `deviceUID` up to `attempts` times, with the watch's backoff between them; an attempt counts only once the engine's
    /// first buffer arrives within the first-buffer wait, as a Bluetooth input can stop or sit silent while it changes profile.
    private func bringUp(_ deviceUID: String?, exact: Bool, attempts: Int, watch: MicWatch) async -> Bool {
        for attempt in 1...max(1, attempts) {
            if attempt > 1 {
                guard (try? await watch.clock.sleep(for: watch.backoff(after: attempt - 1))) != nil else { return false }
            }
            guard session != nil, !stopping else { return false }
            do {
                try await restartEngine(on: deviceUID, exact: exact)
            } catch is CancellationError {
                return false
            } catch {
                ParolaLog.error(.audioCapture, "a microphone switch attempt failed", [.error: .error(error), .attempt: .int(attempt)])
                if (error as? MicrophoneUnavailable)?.problem == .noInput { return false }
                continue
            }
            if await firstBuffer(within: watch) { return true }
            guard session != nil, !stopping else { return false }
            ParolaLog.notice(.audioCapture, "the switched microphone sent no first buffer in time", [.attempt: .int(attempt)])
        }
        return false
    }

    /// Waits for the engine the capture owns to deliver a buffer, a look at a time.
    private func firstBuffer(within watch: MicWatch) async -> Bool {
        for _ in 0..<watch.firstBufferTicks {
            if (gate?.beats ?? 0) > 0 { return true }
            guard (try? await watch.clock.sleep(for: watch.tick)) != nil, session != nil, !stopping else { return false }
        }
        return (gate?.beats ?? 0) > 0
    }

    /// A switch that brought audio starts the restart budget afresh; one that brought an ended capture back watches it again.
    private func settleAfterSwitch(revived: Bool) {
        restartsWithoutAudio = 0
        sequence = nil
        pendingNote = nil
        if revived { startWatching() }
    }

    private func untilRestartEnds() async {
        await withCheckedContinuation { restartWaiters.append($0) }
    }

    private func releaseRestartWaiters() {
        let waiters = restartWaiters
        restartWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Tears the engine down and builds a fresh one off the actor and within the restart limit: on the input the capture
    /// keeps, or the one a switch names; `exact` fails when that input isn't there rather than taking the default.
    private func restartEngine(on deviceUID: String?, exact: Bool = false) async throws {
        guard let current = session, !stopping else { return }
        let started = generation
        let old = engine.map(EngineBox.init)
        engine = nil
        gate?.close()
        gate = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        quietTicks = 0
        waitingTicks = 0
        let opened = try await openOffActor(
            writer: current.writer, continuation: current.bufferContinuation, replacing: old, on: deviceUID,
            exact: exact, within: watch?.restartLimit ?? MicDeadline.restart
        )
        guard session != nil, !stopping, !ended, generation == started else {
            engineQueue.async { opened.abandon() }
            throw CancellationError()
        }
        // An engine that stopped itself between its start and now, as an HFP switch makes it, is a failed restart at once.
        guard opened.engine.isRunning else {
            ParolaLog.error(.audioCapture, "the restarted microphone had already stopped")
            engineQueue.async { opened.abandon() }
            throw MicrophoneUnavailable(.didNotStart)
        }
        adopt(opened)
    }

    /// The engine a start or a restart brought up becomes the capture's; counting for its first buffer starts now.
    private func adopt(_ opened: OpenedInput) {
        engine = opened.engine
        outputScratch = nil
        openedSignature = opened.signature
        gate = opened.gate
        opened.gate.open()
        converters[opened.engineID] = opened.converter
        inputName = opened.name
        observe(opened.engine)
        awaitingFirstBuffer = true
        quietTicks = 0
        waitingTicks = 0
        lastPulse = pulse.beats
        ParolaLog.notice(
            .audioCapture, "the microphone is open",
            [.device: .int(Int(opened.signature.deviceID ?? 0)), .count: .int(opened.channels), .format: .int(opened.rate)]
        )
    }

    /// Runs `openInput` on the engine queue after tearing `old` down there, and gives up after `limit`. A build that answers
    /// after that is stopped where it ran, one still queued then never opens the mic, and one that never answers keeps only the queue.
    private func openOffActor(
        writer: CaptureFileWriter, continuation: AsyncStream<BufferBox>.Continuation, replacing old: EngineBox?, on uid: String?,
        exact: Bool = false, within limit: Duration
    ) async throws -> OpenedInput {
        engineCount &+= 1
        let hardware = hardware, names = watch != nil, pulse = pulse, queue = engineQueue, engineID = engineCount
        let clock: any Clock<Duration> = watch?.restartClock ?? ContinuousClock()
        let claim = Claim()
        return try await withCheckedThrowingContinuation { (waiting: CheckedContinuation<OpenedInput, any Error>) in
            let deadline = Task {
                guard (try? await clock.sleep(for: limit)) != nil, claim.take() else { return }
                ParolaLog.error(.audioCapture, "the microphone's engine did not answer in time")
                waiting.resume(throwing: MicrophoneUnavailable(.noResponse))
            }
            queue.async {
                old?.tearDown()
                guard !claim.isTaken else { return }
                let result = Result {
                    try Self.openInput(
                        hardware: hardware, deviceUID: uid, exact: exact, namesInput: names, writer: writer, continuation: continuation,
                        pulse: pulse, engineID: engineID
                    )
                }
                guard claim.take() else {
                    if case .success(let opened) = result { opened.abandon() }
                    return
                }
                deadline.cancel()
                waiting.resume(with: result)
            }
        }
    }

    /// Builds an engine on the current input, checks its format, taps it into `continuation` and starts it. A first start runs
    /// it on the actor and a restart on the engine queue, so the code that runs after a sleep is the code every Record runs.
    private static func openInput(
        hardware: MicHardware, deviceUID: String?, exact: Bool, namesInput: Bool, writer: CaptureFileWriter,
        continuation: AsyncStream<BufferBox>.Continuation, pulse: TapPulse, engineID: Int
    ) throws -> OpenedInput {
        guard let outFormat = captureFormat() else { throw MicrophoneUnavailable(.unusableFormat) }
        let fresh: any MicInputEngine
        do {
            fresh = try hardware.openInput(deviceUID, exact)
        } catch let unavailable as MicrophoneUnavailable {
            throw unavailable
        } catch {
            ParolaLog.error(.audioCapture, "could not open the microphone input", [.error: .error(error)])
            throw MicrophoneUnavailable(.didNotStart)
        }
        // Read after the device is set, so nothing about the previous input carries over into this engine's tap, mix or converter.
        let hardwareFormat = fresh.hardwareFormat
        if let problem = MicInputCheck.problem(of: hardwareFormat, hasInput: { hardware.hasInput(deviceUID) }) {
            ParolaLog.error(
                .audioCapture, "microphone input can't be tapped",
                [.count: .int(Int(hardwareFormat.channelCount)), .stage: .safe(problem)]
            )
            throw MicrophoneUnavailable(problem)
        }
        guard let tapFormat = MicInputCheck.tapFormat(for: hardwareFormat) else {
            ParolaLog.error(.audioCapture, "no tap format for the microphone input", [.count: .int(Int(hardwareFormat.channelCount))])
            throw MicrophoneUnavailable(.unusableFormat)
        }
        // Every input with more than one channel goes through one mix, so a mic on any input keeps its level.
        let mixFormat: AVAudioFormat? = tapFormat.channelCount > 1
            ? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: tapFormat.sampleRate, channels: 1, interleaved: false)
            : nil
        guard let converter = AVAudioConverter(from: mixFormat ?? tapFormat, to: outFormat) else {
            ParolaLog.fault(.audioCapture, "could not create the audio converter")
            throw MicrophoneUnavailable(.unusableFormat)
        }

        let gate = TapGate()
        let now = hardware.now
        let mixer = mixFormat.map { ChannelMixer(channels: Int(tapFormat.channelCount), sampleRate: tapFormat.sampleRate, into: $0) }
        fresh.installTap(bufferSize: 4096, format: tapFormat) { buffer, time in
            guard gate.isOpen else { return }
            let arrivedAt = now()
            gate.beat()
            pulse.beat()
            guard !writer.isPaused else { return }
            let copied = if let mixer { mixer.mix(buffer) } else { Self.copy(buffer) }
            guard let copy = copied else { return }
            let hostTime = time.isHostTimeValid ? time.hostTime : nil
            let box = BufferBox(
                buffer: copy, capturedAt: hostTime.map { Self.instant(ofHostTime: $0) }, hostTime: hostTime, arrivedAt: arrivedAt, engine: engineID
            )
            if case .dropped = continuation.yield(box) { writer.noteDrop() }
        }

        do {
            try fresh.start()
        } catch {
            ParolaLog.error(.audioCapture, "audio engine failed to start", [.error: .error(error)])
            fresh.removeTap()
            throw MicrophoneUnavailable(.didNotStart)
        }
        let signature = fresh.signature
        return OpenedInput(signature: signature,
            engine: fresh, converter: converter, name: namesInput ? hardware.inputName(deviceUID) : nil, gate: gate,
            channels: Int(tapFormat.channelCount), rate: Int(tapFormat.sampleRate), engineID: engineID
        )
    }

    /// Runs `work` on the engine queue and waits at most `limit` for it; false when it didn't answer in time.
    private func onEngineQueue(within limit: Duration, _ work: @escaping @Sendable () -> Void) async -> Bool {
        let queue = engineQueue, claim = Claim()
        let clock: any Clock<Duration> = watch?.restartClock ?? ContinuousClock()
        return await withCheckedContinuation { (waiting: CheckedContinuation<Bool, Never>) in
            let deadline = Task {
                guard (try? await clock.sleep(for: limit)) != nil, claim.take() else { return }
                waiting.resume(returning: false)
            }
            queue.async {
                work()
                guard claim.take() else { return }
                deadline.cancel()
                waiting.resume(returning: true)
            }
        }
    }

    /// Whether the capture has taken `input` as its own, so a test feeds it only once its buffers count.
    func owns(_ input: AnyObject) -> Bool {
        engine.map { $0 === input } ?? false
    }

    /// Whether a switch waits for a restart in flight, so a test lets that restart finish only then.
    func waitsForRestart() -> Bool {
        !restartWaiters.isEmpty
    }

    /// Lets a test wait until everything queued for the engine so far has run.
    func engineQueueDrained() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in engineQueue.async { done.resume() } }
    }

    private static func captureFormat() -> AVAudioFormat? {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
    }

    /// The engine posts a configuration change when it stops itself for a new input, sample rate or channel count.
    private func observe(_ input: any MicInputEngine) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard watch != nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: input.changeObject, queue: nil
        ) { [weak self] _ in
            Task { await self?.inputChanged() }
        }
    }

    /// Once the change settles, as AirPods take a moment to switch profiles, the capture comes back on the input there is now.
    private func inputChanged() {
        guard let watch, session != nil, !ended, !stopping else { return }
        ParolaLog.notice(.audioCapture, "the microphone's input changed")
        settling?.cancel()
        settling = Task { [weak self] in
            guard (try? await watch.clock.sleep(for: watch.settle)) != nil else { return }
            await self?.settled()
        }
    }

    /// An engine posts a change for its own start, and for things that leave its input as it was: those restart nothing. A
    /// change of device, sample rate or channel count, or an engine that stopped, brings a restart; one that stopped before its
    /// first buffer would otherwise sit silent until the first-buffer wait runs out.
    private func settled() async {
        settling = nil
        guard let engine, let opened = openedSignature else {
            await recover(.inputChanged)
            return
        }
        let now = engine.signature
        let running = engine.isRunning
        let fields: [LogField: LogValue] = [
            .device: .int(Int(now.deviceID ?? 0)), .count: .int(Int(now.channels)), .format: .int(Int(now.sampleRate)),
            .running: .flag(running),
        ]
        if now == opened, running {
            ParolaLog.notice(.audioCapture, "configuration change ignored: same input", fields)
            return
        }
        ParolaLog.notice(.audioCapture, "configuration change: the input is different or stopped", fields)
        await recover(.inputChanged)
    }

    private func startWatching() {
        guard let watch, watching == nil else { return }
        watching = Task { [weak self] in
            while !Task.isCancelled {
                guard (try? await watch.clock.sleep(for: watch.tick)) != nil else { return }
                guard let self, await self.watchTick() else { return }
            }
        }
    }

    /// One look at the tap. Audio since the last look clears the counts and tells any note a restart left. Until a start's
    /// first buffer, the look counts toward `firstBufferTicks`; after it, a recording capture with none for `stallTicks` looks
    /// comes back once more. False once there is nothing left to watch.
    private func watchTick() async -> Bool {
        guard let watch, session != nil, !ended, !stopping else { return false }
        let beats = pulse.beats
        guard beats == lastPulse else {
            lastPulse = beats
            heardAudio()
            return true
        }
        guard !paused, !restarting, retrying == nil else {
            quietTicks = 0
            waitingTicks = 0
            return true
        }
        if awaitingFirstBuffer {
            waitingTicks += 1
            guard waitingTicks >= watch.firstBufferTicks else { return true }
            waitingTicks = 0
            ParolaLog.notice(.audioCapture, "the microphone sent no first buffer in time")
            await recover(.noFirstBuffer)
            return true
        }
        quietTicks += 1
        guard quietTicks >= watch.stallTicks else { return true }
        quietTicks = 0
        ParolaLog.notice(.audioCapture, "the microphone stopped sending buffers")
        await recover(.stalled)
        return true
    }

    /// Any buffer resets the restart budget and ends a run of restarts, whose note is told now.
    private func heardAudio() {
        quietTicks = 0
        waitingTicks = 0
        awaitingFirstBuffer = false
        if restartsWithoutAudio > 0 {
            ParolaLog.notice(.audioCapture, "the microphone is sending again", [.attempt: .int(restartsWithoutAudio)])
        }
        restartsWithoutAudio = 0
        sequence = nil
        if let note = pendingNote {
            pendingNote = nil
            inputHandler?(note)
        }
    }

    /// Restarts the engine on the input there is now and keeps the take. Every restart that brings no audio back draws on one
    /// budget, whatever set it off; a restart that fails is retried after a backoff. The capture ends once the budget is spent,
    /// or at once when there is no input left at all.
    private func recover(_ cause: Cause) async {
        guard let watch, session != nil, !ended, !stopping, !restarting else { return }
        guard !paused else {
            restartWhenResumed = true
            return
        }
        retrying?.cancel()
        retrying = nil
        if sequence == nil { sequence = RecoverySequence(cause: cause, name: inputName, heard: !awaitingFirstBuffer) }
        guard restartsWithoutAudio < watch.attempts else {
            ParolaLog.error(.audioCapture, "the microphone gave up after restarts that brought no audio", [.attempt: .int(restartsWithoutAudio)])
            captureEnded()
            return
        }
        restartsWithoutAudio += 1
        ParolaLog.notice(.audioCapture, "restarting the microphone", [.stage: .safe(cause), .attempt: .int(restartsWithoutAudio)])
        let started = generation
        restarting = true
        do {
            try await restartEngine(on: preferredDeviceUID)
        } catch is CancellationError {
            restarting = false
            return
        } catch {
            restarting = false
            // A restart that failed after the capture was stopped, or replaced, has nothing left to retry or end.
            guard session != nil, !stopping, !ended, generation == started else {
                ParolaLog.notice(.audioCapture, "a microphone restart failed after its capture stopped", [.error: .error(error)])
                return
            }
            if (error as? MicrophoneUnavailable)?.problem == .noInput {
                ParolaLog.error(.audioCapture, "no microphone is left to restart on")
                captureEnded()
                return
            }
            guard restartsWithoutAudio < watch.attempts else {
                ParolaLog.error(.audioCapture, "the microphone gave up after restarts that failed", [.error: .error(error), .attempt: .int(restartsWithoutAudio)])
                captureEnded()
                return
            }
            let wait = watch.backoff(after: restartsWithoutAudio)
            ParolaLog.error(
                .audioCapture, "the microphone restart failed and will be tried again",
                [.error: .error(error), .attempt: .int(restartsWithoutAudio), .elapsed: .duration(wait)]
            )
            retrying = Task { [weak self] in
                guard (try? await watch.clock.sleep(for: wait)) != nil else { return }
                await self?.retry(cause)
            }
            return
        }
        restarting = false
        noteRestart()
    }

    private func retry(_ cause: Cause) async {
        retrying = nil
        await recover(cause)
    }

    /// The note a run of restarts leaves for when audio flows: the new input's name when it changed, or where the capture
    /// carries on after a stall in a take that had been hearing. A note still waiting is kept.
    private func noteRestart() {
        guard let sequence else { return }
        if let name = inputName, name != sequence.name {
            pendingNote = .switched(to: name)
        } else if sequence.cause == .stalled, sequence.heard {
            pendingNote = .resumed(on: inputName)
        }
    }

    /// The input is gone: the engine stops, what was written stays for `prepare()`, and the end handler hears it once per end;
    /// a switch that brought the capture back can end it again.
    private func captureEnded(telling: Bool = true) {
        guard !ended else { return }
        ended = true
        pendingNote = nil
        sequence = nil
        if telling { ParolaLog.error(.audioCapture, "the microphone stopped sending audio") }
        gate?.close()
        gate = nil
        if let engine {
            let box = EngineBox(engine)
            engineQueue.async { box.tearDown() }
        }
        engine = nil
        stopWatching()
        if telling { endHandler?() }
    }

    private func stopWatching() {
        watching?.cancel()
        watching = nil
        settling?.cancel()
        settling = nil
        retrying?.cancel()
        retrying = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard
            buffer.frameLength > 0,
            let src = buffer.floatChannelData,
            let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength),
            let dst = copy.floatChannelData
        else { return nil }
        copy.frameLength = buffer.frameLength
        let bytes = Int(buffer.frameLength) * MemoryLayout<Float>.size
        for ch in 0..<Int(buffer.format.channelCount) { memcpy(dst[ch], src[ch], bytes) }
        return copy
    }

    /// The continuous-clock moment of a host time, which is how a tap stamps its buffer's first sample.
    static func instant(
        ofHostTime hostTime: UInt64, now: UInt64 = mach_absolute_time(), clockNow: ContinuousClock.Instant = .now
    ) -> ContinuousClock.Instant {
        guard now > hostTime else { return clockNow }
        return clockNow - .seconds(AVAudioTime.seconds(forHostTime: now - hostTime))
    }

    private func write(box: BufferBox) {
        levelMeter.record(AudioLevel.normalised(of: box.buffer), capturedAt: box.capturedAt, allZeros: AudioLevel.isAllZeros(box.buffer))

        guard let current = session, let converter = converters[box.engine],
              box.buffer.format == converter.inputFormat, !current.writer.isPaused else { return }
        // Arrival time, not device host time, marks where a buffer ends: host times aren't trusted across inputs.
        let length = Duration.seconds(Double(box.buffer.frameLength) / box.buffer.format.sampleRate)
        var early: AVAudioFrameCount = 0
        if box.engine != writtenEngine {
            if let previous = writtenEngine { flushConverter(of: previous, into: current) }
            converters = converters.filter { $0.key >= box.engine }
            if let last = lastWrittenEnd { writeSilence(lasting: takeTime(from: last, to: box.arrivedAt) - length, into: current) }
            writtenEngine = box.engine
        } else if linesUpNextBuffer, let last = lastWrittenEnd {
            let missed = takeTime(from: last, to: box.arrivedAt) - length
            guard missed > .zero - length else { return }
            if missed > .zero {
                current.writer.writeSilence(missed, format: current.outputFormat)
            } else {
                early = AVAudioFrameCount((.zero - missed).wallSeconds * current.outputFormat.sampleRate)
            }
        } else if let missed = droppedOut(before: box) {
            flushConverter(of: box.engine, into: current)
            converter.reset()
            writeSilence(lasting: missed, into: current)
        }
        linesUpNextBuffer = false
        lastWrittenEnd = box.arrivedAt
        lastCapturedEnd = box.capturedAt.map { $0 + length } ?? box.arrivedAt
        lastHostEnd = box.hostTime.map { $0 + AVAudioTime.hostTime(forSeconds: length.wallSeconds) }
        guard let outBuffer = StreamChunkConverter.convert(
            chunk: box.buffer,
            with: converter,
            to: current.outputFormat,
            reusing: &outputScratch
        ) else { return }
        if let captureMute, let channel = outBuffer.floatChannelData?[0] {
            let samples = UnsafeMutableBufferPointer(start: channel, count: Int(outBuffer.frameLength))
            if let first = box.capturedAt {
                captureMute.silence(samples, startingAt: first)
            } else {
                captureMute.silence(samples, endingAt: box.arrivedAt)
            }
        }
        if early > 0 { outBuffer.dropFirst(early) }
        current.writer.write(outBuffer)
    }

    /// A converter holds back the end of what it was given until more comes; an engine that gave way sends no more, so that end
    /// is written now, before the gap, or everything after would land early by as much.
    private func flushConverter(of engineID: Int, into current: Session) {
        guard let converter = converters[engineID],
              let tail = AVAudioPCMBuffer(pcmFormat: current.outputFormat, frameCapacity: 4_096) else { return }
        var status = AVAudioConverterOutputStatus.haveData
        var rounds = 0
        while status == .haveData, rounds < 8 {
            rounds += 1
            tail.frameLength = 0
            var error: NSError?
            status = converter.convert(to: tail, error: &error) { _, inputStatus in
                inputStatus.pointee = .endOfStream
                return nil
            }
            guard status != .error, tail.frameLength > 0 else { return }
            if let captureMute, let end = lastCapturedEnd, let channel = tail.floatChannelData?[0] {
                captureMute.silence(UnsafeMutableBufferPointer(start: channel, count: Int(tail.frameLength)), endingAt: end)
            }
            current.writer.write(tail)
        }
    }

    /// How long an engine that kept running sent nothing before `box`, by when both buffers were captured: under load they arrive
    /// late and in one go, which is no loss.
    private func droppedOut(before box: BufferBox) -> Duration? {
        guard let reached = lastHostEnd, let start = box.hostTime, start > reached else { return nil }
        let missed = Duration.seconds(AVAudioTime.seconds(forHostTime: start - reached))
        return missed > Self.jitter ? missed : nil
    }

    /// The stretch a restart or a drop-out lost is written as silence, so what follows stays where it was said on the take's clock and against a meeting's other side.
    private func writeSilence(lasting gap: Duration, into current: Session) {
        guard gap > Self.jitter else { return }
        ParolaLog.notice(.audioCapture, "filled the microphone's gap with silence", [.elapsed: .duration(gap)])
        current.writer.writeSilence(gap, format: current.outputFormat)
    }

    /// What a take counts between two moments: the Mac's sleep is no part of it.
    private func takeTime(from last: ContinuousClock.Instant, to moment: ContinuousClock.Instant) -> Duration {
        last.duration(to: moment) - (hardware.asleep() - asleepAtLastEnd)
    }

    public func prepare() async throws -> URL {
        guard let current = session else {
            throw ParolaError.captureUnavailable("recording was not started")
        }
        guard let url = current.outputURL else {
            await stop()
            throw ParolaError.captureUnavailable("a sample capture keeps no file")
        }
        let writer = current.writer
        await stop()
        if let failure = writer.failure {
            ParolaLog.error(
                .audioRecording,
                "take cut short by a write failure",
                [.count: .int(writer.droppedChunks)]
            )
            throw CaptureInterrupted(url: url, reason: failure)
        }
        return url
    }

    public func cancel() async {
        guard session != nil || !starting else {
            // The start under way sees the new generation and closes what it opens.
            generation &+= 1
            return
        }
        let url = session?.outputURL
        await stop()
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    /// `stopping` is set before the first await, so a restart, a settle or a watch look that lands during the drain brings nothing up.
    private func stop() async {
        guard let current = session else { return }
        guard !stopping else {
            await current.consumerTask.value
            return
        }
        stopping = true
        stopWatching()
        gate?.close()
        gate = nil
        if let engine {
            self.engine = nil
            // The engine stops and its tap comes off on the engine queue before finish() closes the stream. A HAL that doesn't
            // answer holds that queue, and the take finishes without waiting for it.
            let box = EngineBox(engine)
            let stopped = await onEngineQueue(within: watch?.stopLimit ?? MicDeadline.stop) { box.tearDown() }
            if !stopped { ParolaLog.error(.audioCapture, "the microphone did not stop in time; finishing the take without it") }
        }
        endHandler = nil
        current.bufferContinuation.finish()
        await current.consumerTask.value
        if let writtenEngine { flushConverter(of: writtenEngine, into: current) }
        current.writer.close()
        session = nil
        converters = [:]
        outputScratch = nil
        levelMeter.reset()
        stopping = false
    }
}

/// Counts the buffers a tap delivers, paused or not, so a watch can tell an input that stopped from one gone quiet.
final class TapPulse: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)

    func beat() {
        count.withLock { $0 &+= 1 }
    }

    var beats: Int { count.withLock { $0 } }

    private let sound = OSAllocatedUnfairLock(initialState: 0)

    /// Counts a buffer that carried any sample but zero, from a tap that looks.
    func heard() {
        sound.withLock { $0 &+= 1 }
    }

    var sounds: Int { sound.withLock { $0 } }
}

/// Lets a tap's buffers through only while the capture owns its engine: from the moment the actor takes it until it lets it go, so
/// a buffer from an old or a late engine never counts as the take's audio. It counts the buffers it let through.
final class TapGate: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)
    private let count = OSAllocatedUnfairLock(initialState: 0)

    var isOpen: Bool { state.withLock { $0 } }
    var beats: Int { count.withLock { $0 } }

    func open() {
        state.withLock { $0 = true }
    }

    func close() {
        state.withLock { $0 = false }
    }

    func beat() {
        count.withLock { $0 &+= 1 }
    }
}

/// The first of two racers to call `take()` wins.
private final class Claim: Sendable {
    private let taken = OSAllocatedUnfairLock(initialState: false)

    func take() -> Bool {
        taken.withLock { taken in
            defer { taken = true }
            return !taken
        }
    }

    var isTaken: Bool { taken.withLock { $0 } }
}

/// Unchecked Sendable: built on the engine queue and handed to the actor once, or abandoned on that queue; never touched from both.
private final class OpenedInput: @unchecked Sendable {
    let engine: any MicInputEngine
    let converter: AVAudioConverter
    let name: String?
    let gate: TapGate
    let channels: Int
    let rate: Int
    let signature: MicInputSignature
    let engineID: Int

    init(
        signature: MicInputSignature, engine: any MicInputEngine, converter: AVAudioConverter, name: String?, gate: TapGate,
        channels: Int, rate: Int, engineID: Int
    ) {
        self.engineID = engineID
        self.signature = signature
        self.engine = engine
        self.converter = converter
        self.name = name
        self.gate = gate
        self.channels = channels
        self.rate = rate
    }

    func abandon() {
        gate.close()
        engine.stop()
        engine.removeTap()
    }
}

/// Unchecked Sendable: the actor lets go of the engine before handing it over, and only the engine queue tears it down.
private final class EngineBox: @unchecked Sendable {
    let engine: any MicInputEngine

    init(_ engine: any MicInputEngine) {
        self.engine = engine
    }

    /// Stops first, so nothing changes the input node while the HAL's IO thread still runs it.
    func tearDown() {
        engine.stop()
        engine.removeTap()
    }
}

/// Unchecked Sendable: each box owns a freshly-copied PCM buffer, handed off once to a single consumer.
private final class BufferBox: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    let capturedAt: ContinuousClock.Instant?
    let hostTime: UInt64?
    /// When the tap handed it over, on the capture's own clock.
    let arrivedAt: ContinuousClock.Instant
    /// Which of the capture's engines delivered it.
    let engine: Int
    init(buffer: AVAudioPCMBuffer, capturedAt: ContinuousClock.Instant?, hostTime: UInt64?, arrivedAt: ContinuousClock.Instant, engine: Int) {
        self.arrivedAt = arrivedAt
        self.buffer = buffer
        self.capturedAt = capturedAt
        self.hostTime = hostTime
        self.engine = engine
    }
}

extension MicAudioSource {
    #if canImport(CoreAudio) && os(macOS)
    /// A device that isn't connected leaves the node on the default input, unless `exact` asks for that device or none.
    static func applyInputDevice(uid: String, to inputNode: AVAudioInputNode, exact: Bool = false) throws {
        guard var deviceID = AudioDevices.deviceID(forUID: uid) else {
            if exact { throw MicrophoneUnavailable(.noInput) }
            return
        }
        guard let unit = inputNode.audioUnit else { return }
        let status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status != noErr {
            ParolaLog.error(.audioCapture, "could not set the input device", [.count: .int(Int(status))])
            throw MicrophoneUnavailable(.didNotStart)
        }
    }
    #else
    static func applyInputDevice(uid: String, to inputNode: AVAudioInputNode, exact: Bool = false) throws {}
    #endif
}

