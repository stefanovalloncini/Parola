import Foundation
import os
@preconcurrency import WhisperKit

struct ConfirmedAudioBatch: Sendable {
    var segments: [TranscriptionSegment]
    var audioWindow: [Float]
    var windowStartSeconds: Double
}

/// Replaces WhisperKit's AudioStreamTranscriber with a loop that keeps only unconfirmed audio; emitted timestamps stay absolute.
actor StreamingRealtimeLoop {
    struct Configuration: Sendable {
        var requiredSegmentsForConfirmation = 2
        var silenceThreshold = VoiceActivity.silenceThreshold
        var compressionCheckWindow = 60
        var useVAD = true
        var purgePadSeconds: Double = 2
        var maxWindowSeconds: Double = 60
        var sampleRate = WhisperKit.sampleRate
        var wantsConfirmedAudio = false
        /// A stop during the model load waits for the model and decodes what was captured; without it the stop drops that audio.
        var waitsForModelOnStop = false
        /// How long such a stop waits before it gives up on the words; the take keeps its audio.
        var maxModelWaitOnStop: Duration = .seconds(120)
        /// How far held audio may run past `maxWindowSeconds` during the model load before it's cut back, so the cut isn't paid per buffer.
        var preModelSlackSeconds: Double = 5
        /// A segment ending this long before the end of the decoded window is confirmed even while held back. Nil leaves confirmation to the holdback alone.
        var forceConfirmAfterSeconds: Double?
        /// A decode never starts earlier than this long before the end of the window. Nil decodes from the oldest unconfirmed audio.
        var maxDecodeSeconds: Double?
        /// A decode starts this long before the held audio so its first word is written with the confirmed words to its left, unless the confirmed text ended a sentence. Nil starts at the held audio.
        var leftContextSeconds: Double?
        /// A decode starts this far before the first held-back segment instead of at the confirmed end. Nil starts at the confirmed end.
        var heldSegmentBackoffSeconds: Double?
        /// How much audio must arrive since the last decode before the next one runs.
        var minNewAudioSeconds: Double = 1
        /// At the stop, this much voice heard past the printed lines is decoded again from where they end. Nil prints them as they are.
        var unwrittenVoiceSeconds: Double? = 1
        /// The run goes on past a decode that fails and reads its audio again with the next, for a take whose file keeps what no decode wrote.
        var outlivesFailedDecodes = false
        /// How many may fail in a row, each with a second more of audio, before such a run ends after all; nil never ends it.
        var failedDecodesAllowed: Int?
    }

    typealias Transcribe = @Sendable ([Float], DecodingOptions, @escaping TranscriptionCallback) async throws -> TranscriptionResult

    /// Lines a decode is about to confirm, given back as they should print.
    typealias Confirming = @Sendable (_ lines: [TranscriptionSegment], _ context: ConfirmContext) async throws -> [TranscriptionSegment]

    /// What a check on lines about to confirm can see: the decoded window, where it starts, the language the decode
    /// came out in, and where the lines around them end and start, all in the take's seconds.
    struct ConfirmContext: Sendable {
        var window: [Float]
        var windowStart: Double
        var language: String
        var before: Double?
        var after: Double?
    }

    /// Audio heard before a decode, past the printed lines: the window, where it starts and where those lines end, in
    /// the take's seconds.
    typealias HearAhead = @Sendable (_ window: [Float], _ windowStart: Double, _ printedEnd: Double) async -> Void

    struct Decoder: Sendable {
        var options: DecodingOptions
        var transcribe: Transcribe
        var confirming: Confirming?
        /// Lets the check hear what the person finished saying while they go on, so the Stop doesn't have to.
        var hearingAhead: HearAhead?

        init(
            options: DecodingOptions, transcribe: @escaping Transcribe, confirming: Confirming? = nil,
            hearingAhead: HearAhead? = nil
        ) {
            self.options = options
            self.transcribe = transcribe
            self.confirming = confirming
            self.hearingAhead = hearingAhead
        }
    }

    struct Dependencies: Sendable {
        enum Model: Sendable {
            case ready(Transcribe)
            /// Loads once capture is up; decodes wait for it and use the options it brings.
            case loading(@Sendable () async throws -> Decoder)
        }

        var requestPermission: @Sendable () async -> Bool
        /// The callback's Bool reports whether it took the buffer, so a caller can gate another consumer on the same decision.
        var startCapture: @Sendable (@escaping @Sendable ([Float]) -> Bool) async throws -> Void
        var stopCapture: @Sendable () -> Void
        /// Called instead of `stopCapture` when a stop lands while `startCapture` is still running, so a start that can be cut short is.
        var interruptStart: (@Sendable () -> Void)?
        /// Registers the handler the capture calls if it ends by itself; the run then fails with that error.
        var whenCaptureEnds: (@Sendable (_ handler: @escaping @Sendable (any Error) -> Void) -> Void)?
        var model: Model
        var tick: @Sendable () async throws -> Void
        /// Brings the running capture back up in place; nil restarts it with `stopCapture` and `startCapture`.
        var restartCapture: (@Sendable () async throws -> Void)?
        /// Moves the running capture onto another input; nil when it can't.
        var switchInput: (@Sendable (_ deviceUID: String?) async -> MicSwitchOutcome)?

        init(
            requestPermission: @escaping @Sendable () async -> Bool,
            startCapture: @escaping @Sendable (@escaping @Sendable ([Float]) -> Bool) async throws -> Void,
            stopCapture: @escaping @Sendable () -> Void,
            interruptStart: (@Sendable () -> Void)? = nil,
            whenCaptureEnds: (@Sendable (_ handler: @escaping @Sendable (any Error) -> Void) -> Void)? = nil,
            transcribe: @escaping Transcribe,
            tick: @escaping @Sendable () async throws -> Void
        ) {
            self.init(
                requestPermission: requestPermission, startCapture: startCapture, stopCapture: stopCapture,
                interruptStart: interruptStart, whenCaptureEnds: whenCaptureEnds, model: .ready(transcribe), tick: tick
            )
        }

        init(
            requestPermission: @escaping @Sendable () async -> Bool,
            startCapture: @escaping @Sendable (@escaping @Sendable ([Float]) -> Bool) async throws -> Void,
            stopCapture: @escaping @Sendable () -> Void,
            interruptStart: (@Sendable () -> Void)? = nil,
            whenCaptureEnds: (@Sendable (_ handler: @escaping @Sendable (any Error) -> Void) -> Void)? = nil,
            model: Model,
            tick: @escaping @Sendable () async throws -> Void,
            restartCapture: (@Sendable () async throws -> Void)? = nil,
            switchInput: (@Sendable (_ deviceUID: String?) async -> MicSwitchOutcome)? = nil
        ) {
            self.restartCapture = restartCapture
            self.switchInput = switchInput
            self.requestPermission = requestPermission
            self.startCapture = startCapture
            self.stopCapture = stopCapture
            self.interruptStart = interruptStart
            self.whenCaptureEnds = whenCaptureEnds
            self.model = model
            self.tick = tick
        }
    }

    /// What a load throws when the person wants no model: the run ends as one that gave up waiting for it.
    struct ModelDeclined: Error {}

    enum Outcome: Sendable {
        case stopped
        case cancelled
        case permissionDenied
        case failed(any Error)
        /// Capture was up when the model failed to load, so nothing was decoded.
        case modelFailed(any Error)
        /// A stop gave up waiting for the model, or the person wanted none, so the take has its audio and no transcript.
        case stoppedWithoutModel
    }

    /// While the model loads, pending audio past `trimAbove` samples is cut back to its newest `keep`.
    private struct PendingLimit: Sendable {
        var keep: Int
        var trimAbove: Int
    }

    private struct StopSignal: Sendable {
        var requested = false
        var interruptsDecode: Bool?
        var interruptedDecode = false
    }

    private struct Inbox: Sendable {
        var pending: [Float] = []
        var energies: [(rel: Float, avg: Float, samples: Int)] = []
        var limit: PendingLimit?
        var dropped = 0
    }

    /// Where in the take the audio handed to the running decode starts, in seconds.
    @TaskLocal static var decodedFrom: Double?

    // Trimming old entries is safe: VAD only reads a recent suffix (baseline over the last 20, voice check over the new-audio span).
    private static let maxEnergyEntries = 4096
    private static let waitingForSpeech = LiveCaptionsState.waitingPlaceholder

    /// Yields once decodes can run and finishes then, or as the run ends without them: a caller waits on it for the model.
    nonisolated let decoderReady: AsyncStream<Void>

    private let config: Configuration
    private let baseDecodingOptions: DecodingOptions
    private let deps: Dependencies
    private let onPartial: @Sendable (String) -> Void
    private let onEnergy: @Sendable (Float) -> Void
    private let onConfirmed: @Sendable (ConfirmedAudioBatch) -> Void
    private let levelMeter: LevelMeter
    private let backlog: LiveBacklog
    private let inbox: OSAllocatedUnfairLock<Inbox>
    private let paused = OSAllocatedUnfairLock(initialState: false)
    private let stopSignal = OSAllocatedUnfairLock(initialState: StopSignal())
    private let decoderReadySignal: AsyncStream<Void>.Continuation
    private let clock: any Clock<Duration>

    private var window: [Float] = []
    private var windowStartSample = 0
    private var lastTranscribedTotal = 0
    /// Where the audio the decodes since then read without writing a line starts: a word cut by a decode's end, or a
    /// window too short for WhisperKit to decode, is still unwritten at the stop.
    private var unwrittenFrom: Int?
    private var failedDecodesInARow = 0
    private var lastConfirmedEndSeconds: Float = 0
    private var unconfirmedSegments: [TranscriptionSegment] = []
    private var currentText = ""
    private var recentConfirmedWords: [ConfirmedWord] = []
    private var stripsWordTimings = false
    private var lastConfirmedSegmentStart: Double?
    private var confirmedEndedSentence = false
    private var confirmations = 0
    private var lastDecodeLanguage: String?
    private var heldAnchorSeconds: Double?
    private var isRunning = false
    private var didStopCapture = false
    private var startingCapture = false
    private var stopRequested = false
    private var flushesOnStop = true
    private var permissionWait: CheckedContinuation<Bool?, Never>?
    private var modelLoad: Task<Decoder, any Error>?
    private var modelWaitLimit: Task<Void, Never>?
    private var gaveUpOnModel = false
    private var interruptedTotal: Int?
    private var captureEndError: (any Error)?
    private var decoding = false
    private var stoppedAt: ContinuousClock.Instant?
    private var decodingAtStop = false

    /// `decodingOptions` go with a ready `transcribe`; a model that loads brings its own.
    init(
        configuration: Configuration,
        decodingOptions: DecodingOptions = DecodingOptions(),
        dependencies: Dependencies,
        levelMeter: LevelMeter = LevelMeter(),
        backlog: LiveBacklog = LiveBacklog(),
        clock: any Clock<Duration> = ContinuousClock(),
        onPartial: @escaping @Sendable (String) -> Void,
        onEnergy: @escaping @Sendable (Float) -> Void,
        onConfirmed: @escaping @Sendable (ConfirmedAudioBatch) -> Void
    ) {
        self.config = configuration
        self.clock = clock
        self.baseDecodingOptions = decodingOptions
        self.deps = dependencies
        self.onPartial = onPartial
        self.onEnergy = onEnergy
        self.onConfirmed = onConfirmed
        self.levelMeter = levelMeter
        self.backlog = backlog
        var inbox = Inbox()
        if case .loading = dependencies.model {
            let sampleRate = Double(configuration.sampleRate)
            // No decode keeps more than maxWindowSeconds, so older audio held for the model would only be dropped later.
            inbox.limit = PendingLimit(
                keep: Int(configuration.maxWindowSeconds * sampleRate),
                trimAbove: Int((configuration.maxWindowSeconds + configuration.preModelSlackSeconds) * sampleRate)
            )
        }
        self.inbox = OSAllocatedUnfairLock(initialState: inbox)
        (decoderReady, decoderReadySignal) = AsyncStream.makeStream()
    }

    func run() async -> Outcome {
        defer { decoderReadySignal.finish() }
        guard let granted = await permission() else { return .stopped }
        guard granted else {
            ParolaLog.notice(.streaming, "microphone permission denied")
            return .permissionDenied
        }
        // stop() can land while the first-run prompt is up; Allow must not bring up a mic nobody can stop.
        guard !stopRequested else { return .stopped }
        let startedAt = ContinuousClock.now
        startingCapture = true
        deps.whenCaptureEnds? { [weak self] error in Task { await self?.captureEnded(error) } }
        do {
            try await deps.startCapture { [weak self] buffer in self?.ingest(buffer) ?? false }
        } catch {
            startingCapture = false
            let heldPaused = paused.withLock { $0 } && !stopRequested
            ParolaLog.error(.streaming, "streaming capture failed to start", [.error: .error(error)])
            if !heldPaused {
                stopCapture()
                guard !stopRequested else { return .stopped }
                return .failed(error)
            }
        }
        startingCapture = false
        // A stop that landed during the start only interrupted it, so whatever came up is stopped now.
        guard !stopRequested else {
            stopCapture()
            return .stopped
        }
        if let captureEndError { return endedRun(captureEndError) }
        isRunning = true
        let decoder: Decoder
        switch deps.model {
        case .ready(let transcribe):
            decoder = Decoder(options: baseDecodingOptions, transcribe: transcribe)
        case .loading(let load):
            markWaitingForSpeech()
            let loaded = await loadedModel(load)
            if let captureEndError { return endedRun(captureEndError) }
            guard isRunning || (flushesOnStop && config.waitsForModelOnStop) else {
                return flushesOnStop ? .stopped : .cancelled
            }
            switch loaded {
            case .success(let ready):
                decoder = ready
            case .failure(let error):
                isRunning = false
                stopCapture()
                if Task.isCancelled { return .cancelled }
                return gaveUpOnModel || error is ModelDeclined ? .stoppedWithoutModel : .modelFailed(error)
            }
        }
        decoderReadySignal.yield()
        decoderReadySignal.finish()
        while isRunning {
            do {
                try await iterate(with: decoder)
            } catch is CancellationError {
                isRunning = false
                stopCapture()
                return .cancelled
            } catch {
                if failedDecodesInARow <= 1 {
                    ParolaLog.error(
                        .streaming, "streaming iteration failed",
                        [.elapsed: .duration(startedAt.duration(to: .now)), .error: .error(error)]
                    )
                }
                if config.outlivesFailedDecodes, failedDecodesInARow > 0, failedDecodesInARow < config.failedDecodesAllowed ?? .max { continue }
                isRunning = false
                stopCapture()
                guard stopRequested, flushesOnStop else { return .failed(error) }
            }
        }
        if let captureEndError {
            if flushesOnStop { await finalFlush(with: decoder) }
            return endedRun(captureEndError)
        }
        guard flushesOnStop else { return .cancelled }
        // Runs on this task, never from stop(): a flush entering the actor mid-iterate
        // would race the in-flight decode on the shared TranscribeTask.
        await finalFlush(with: decoder)
        // A cancel that lands during the flush still discards the take.
        return flushesOnStop ? .stopped : .cancelled
    }

    /// Waits for the model while capture fills the inbox; a stop or a cancel cancels the load.
    private func loadedModel(_ load: @escaping @Sendable () async throws -> Decoder) async -> Result<Decoder, any Error> {
        let loading = Task { try await load() }
        modelLoad = loading
        let result = await withTaskCancellationHandler {
            await loading.result
        } onCancel: {
            loading.cancel()
        }
        modelLoad = nil
        modelWaitLimit?.cancel()
        modelWaitLimit = nil
        takeAudioHeldForModel()
        return result
    }

    private func limitModelWait() {
        guard modelLoad != nil, modelWaitLimit == nil else { return }
        let limit = config.maxModelWaitOnStop
        modelWaitLimit = Task { [clock] in
            try? await Task.sleep(for: limit, clock: clock)
            if Task.isCancelled { return }
            self.giveUpOnModel()
        }
    }

    private func giveUpOnModel() {
        guard let modelLoad else { return }
        gaveUpOnModel = true
        ParolaLog.notice(
            .streaming, "a stopped take gave up waiting for its model", [.elapsed: .duration(config.maxModelWaitOnStop)]
        )
        modelLoad.cancel()
    }

    /// Moves what capture held during the load into the window and lets go of the room it took.
    private func takeAudioHeldForModel() {
        let (held, dropped) = inbox.withLock { box -> ([Float], Int) in
            let taken = (box.pending, box.dropped)
            box.pending = []
            box.dropped = 0
            box.limit = nil
            return taken
        }
        if dropped > 0 {
            ParolaLog.notice(
                .streaming, "the model load outlasted the audio buffer, so its oldest audio was dropped",
                [.audioSeconds: .seconds(Double(dropped) / Double(config.sampleRate))]
            )
        }
        windowStartSample += dropped
        lastTranscribedTotal = max(lastTranscribedTotal, windowStartSample)
        window.append(contentsOf: held)
    }

    /// Decodes audio that arrived after the last iteration — the 1-second cadence gate
    /// would otherwise drop the user's final word at stop — and promotes whatever ends
    /// up unconfirmed: with no further audio coming, the last hypothesis is final.
    private func finalFlush(with decoder: Decoder) async {
        let stoppedAt = stoppedAt ?? .now
        StopTrace.log(.runningDecode, since: stoppedAt, [.running: .flag(decodingAtStop), .cancelled: .flag(interruptedTotal != nil)])
        await StopTrace.during { await flush(with: decoder) }
        StopTrace.log(.flush, since: stoppedAt)
    }

    private func flush(with decoder: Decoder) async {
        drainInbox()
        let printedBefore = confirmations
        if let interruptedTotal {
            await flushAfterInterrupt(at: interruptedTotal, with: decoder)
        } else {
            enforceWindowCap()
            let totalSamples = windowStartSample + window.count
            let from = min(unwrittenFrom ?? lastTranscribedTotal, lastTranscribedTotal)
            let newSeconds = Float(totalSamples - from) / Float(config.sampleRate)
            if newSeconds > 0.05, voiceDetectedInTail(newSeconds) {
                lastTranscribedTotal = totalSamples
                await decodeTail(with: decoder)
            }
        }
        await printHeldLines(with: decoder)
        if confirmations != printedBefore { await decodeVoicePastPrintedLines(with: decoder) }
    }

    private func printHeldLines(with decoder: Decoder) async {
        guard !unconfirmedSegments.isEmpty else { return }
        let before = Double(lastConfirmedEndSeconds)
        if let last = unconfirmedSegments.last, last.end > lastConfirmedEndSeconds {
            lastConfirmedEndSeconds = last.end
        }
        let lines = heardAtStop(unconfirmedSegments, with: decoder)
        unconfirmedSegments = []
        guard !lines.isEmpty else { return }
        let printed = await checked(lines, before: before, after: nil, language: lastDecodeLanguage, with: decoder)
        confirm(makeBatch(lines, printing: printed))
    }

    /// Whisper can end a decode after a window's first line while voice runs on (an English remark, then Italian); a
    /// dictation that short confirms nothing mid-take, so the stop decodes the voice past the printed lines from their end.
    private func decodeVoicePastPrintedLines(with decoder: Decoder) async {
        guard config.useVAD, let needed = config.unwrittenVoiceSeconds else { return }
        for _ in 0..<Self.maxDecodesPastPrintedLines {
            let printedEnd = Double(lastConfirmedEndSeconds)
            let voiced = voicedSeconds(after: printedEnd + Self.lineEndSlackSeconds)
            guard voiced >= needed else { return }
            let started = ContinuousClock.now
            let printedBefore = confirmations
            _ = try? await transcribeWindow(with: decoder, confirmAll: true)
            StopTrace.ended(.voicePastLines, since: started, [.audioSeconds: .seconds(voiced), .offset: .seconds(printedEnd)])
            guard confirmations != printedBefore, Double(lastConfirmedEndSeconds) > printedEnd else { return }
        }
    }

    private static let maxDecodesPastPrintedLines = 2
    /// Whisper ends a line on a coarse timestamp, often before its last word has died away.
    private static let lineEndSlackSeconds = 0.5

    /// Seconds of the loop's voiced readings in the audio heard after `start`.
    private func voicedSeconds(after start: Double) -> Double {
        let rate = Double(config.sampleRate)
        let lower = Int(start * rate)
        let heardEnd = windowStartSample + window.count
        let voiced = inbox.withLock { box in
            var bufferEnd = heardEnd + box.pending.count
            var voiced = 0
            for entry in box.energies.reversed() {
                let bufferStart = bufferEnd - entry.samples
                defer { bufferEnd = bufferStart }
                if bufferEnd <= lower { break }
                if entry.rel > config.silenceThreshold { voiced += bufferEnd - max(bufferStart, lower) }
            }
            return voiced
        }
        return Double(voiced) / rate
    }

    /// At the stop, a line over audio the loop heard no voice in is Whisper writing into the silent tail: checking it
    /// would cost a detect and a decode only to throw it away, so it goes first. Lines no check reads print as decoded.
    private func heardAtStop(_ lines: [TranscriptionSegment], with decoder: Decoder) -> [TranscriptionSegment] {
        guard config.useVAD, decoder.confirming != nil else { return lines }
        let kept = lines.filter { voiceHeard(from: Double($0.start), to: Double($0.end)) }
        StopTrace.ended(.heldLines, since: .now, [.analyzed: .int(lines.count), .count: .int(kept.count)])
        return kept
    }

    /// The loop's own reading of the audio between two points of the take, over a word's length at least; audio its
    /// readings no longer reach counts as voice.
    private func voiceHeard(from start: Double, to end: Double) -> Bool {
        let rate = Double(config.sampleRate)
        let needed = Int(VoiceActivity.minimumRunSeconds * Float(config.sampleRate))
        let lower = Int(start * rate)
        let upper = max(Int(end * rate), lower + needed)
        let heardEnd = windowStartSample + window.count
        return inbox.withLock { box in
            var bufferEnd = heardEnd + box.pending.count
            var run = 0
            for entry in box.energies.reversed() {
                let bufferStart = bufferEnd - entry.samples
                defer { bufferEnd = bufferStart }
                if bufferStart >= upper { continue }
                if bufferEnd <= lower { return false }
                run = entry.rel > config.silenceThreshold ? run + entry.samples : 0
                if run >= needed { return true }
            }
            return true
        }
    }

    /// The decode a stop cut short saw `interruptedTotal` samples; a silent tail after them leaves it the same input, so the result matches a stop that waited for it.
    private func flushAfterInterrupt(at interruptedTotal: Int, with decoder: Decoder) async {
        let totalSamples = windowStartSample + window.count
        let tailSeconds = Float(totalSamples - interruptedTotal) / Float(config.sampleRate)
        let tailHasVoice = tailSeconds > 0.05 && voiceDetectedInTail(tailSeconds)
        let decodedCount = tailHasVoice ? window.count : max(0, interruptedTotal - windowStartSample)
        lastTranscribedTotal = windowStartSample + decodedCount
        await decodeTail(with: decoder, samples: Array(window.prefix(decodedCount)))
    }

    /// No decode follows this one, so audio it fails on is never written.
    private func decodeTail(with decoder: Decoder, samples: [Float]? = nil) async {
        do {
            try await transcribeWindow(with: decoder, samples: samples, confirmAll: true)
        } catch {
            if config.outlivesFailedDecodes { backlog.markDropped() }
        }
    }

    // Mirrors iterate()'s gate so a silent tail (VAD held it back all along) isn't
    // suddenly decoded at stop — Whisper hallucinates on long silence.
    private func voiceDetectedInTail(_ newSeconds: Float) -> Bool {
        guard config.useVAD else { return true }
        return voiceDetected(inNext: newSeconds, wholeSpan: true)
    }

    /// Decided once, when the stop first shows during a decode: it is cut short only if the audio that arrived since the decode began holds speech, as the flush must decode that anyway; a silent tail lets the decode finish and be promoted.
    nonisolated private func stopInterruptsDecode() -> Bool {
        let (requested, decided) = stopSignal.withLock { ($0.requested, $0.interruptsDecode) }
        guard requested else { return false }
        if let decided { return decided }
        let tailSamples = inbox.withLock { $0.pending.count }
        let tailSeconds = Float(tailSamples) / Float(config.sampleRate)
        let interrupts = tailSeconds > 0.05 && (!config.useVAD || voiceDetected(inNext: tailSeconds, wholeSpan: true))
        stopSignal.withLock { $0.interruptsDecode = interrupts }
        return interrupts
    }

    /// `wholeSpan` is for the stop: isVoiceDetected ignores the newest second of a span over two seconds, where a last word sits; it wants 0.2 s of unbroken voiced buffers so the Stop click alone does not count.
    nonisolated private func voiceDetected(inNext seconds: Float, wholeSpan: Bool = false) -> Bool {
        if wholeSpan { return voicedRunLongEnough(inLast: seconds) }
        let considered = max(0, Int(seconds / 0.1))
        let energies = inbox.withLock { $0.energies.suffix(considered).map(\.rel) }
        return AudioProcessor.isVoiceDetected(
            in: energies,
            nextBufferInSeconds: seconds,
            silenceThreshold: config.silenceThreshold
        )
    }

    nonisolated private func voicedRunLongEnough(inLast seconds: Float) -> Bool {
        let covered = Int((seconds * Float(config.sampleRate)).rounded(.up))
        let needed = Int(VoiceActivity.minimumRunSeconds * Float(config.sampleRate))
        return inbox.withLock { box in
            var seen = 0
            var run = 0
            for entry in box.energies.reversed() where seen < covered {
                seen += entry.samples
                run = entry.rel > config.silenceThreshold ? run + entry.samples : 0
                if run >= needed { return true }
            }
            return false
        }
    }

    func stop() {
        if stoppedAt == nil {
            stoppedAt = .now
            decodingAtStop = decoding
        }
        stopRequested = true
        isRunning = false
        if flushesOnStop { stopSignal.withLock { $0.requested = true } }
        if flushesOnStop && config.waitsForModelOnStop {
            limitModelWait()
        } else {
            modelLoad?.cancel()
        }
        if startingCapture {
            deps.interruptStart?()
        } else {
            stopCapture()
        }
        answerPermission(nil)
    }

    /// An unanswered microphone prompt never calls back, so a stop stops waiting for it; nil means the stop came first.
    private func permission() async -> Bool? {
        guard !stopRequested else { return nil }
        let request = deps.requestPermission
        return await withCheckedContinuation { continuation in
            permissionWait = continuation
            Task {
                let granted = await request()
                self.answerPermission(granted)
            }
        }
    }

    private func answerPermission(_ granted: Bool?) {
        permissionWait?.resume(returning: granted)
        permissionWait = nil
    }

    private func captureEnded(_ error: any Error) {
        guard !stopRequested, captureEndError == nil else { return }
        captureEndError = error
        isRunning = false
        modelLoad?.cancel()
        if !startingCapture { stopCapture() }
    }

    private func endedRun(_ error: any Error) -> Outcome {
        stopCapture()
        return .failed(error)
    }

    func cancel() {
        flushesOnStop = false
        stop()
    }

    /// Stops the capture and starts it again with the same ingest, keeping the decode state; a loop that has not started, or has been asked to stop, does nothing.
    func restartCapture() async throws {
        guard isRunning, !stopRequested, !startingCapture, !didStopCapture else { return }
        startingCapture = true
        defer {
            startingCapture = false
            // A stop that landed during the start only interrupted it, so whatever came up is stopped now.
            if stopRequested { stopCapture() }
        }
        if let restart = deps.restartCapture {
            try await restart()
            return
        }
        deps.stopCapture()
        try await deps.startCapture { [weak self] buffer in self?.ingest(buffer) ?? false }
    }

    /// Moves the running capture onto another input, as `restartCapture` brings it back: a stop meanwhile is held until it answers.
    func switchInput(to deviceUID: String?) async -> MicSwitchOutcome {
        guard isRunning, !stopRequested, !startingCapture, !didStopCapture, let switchInput = deps.switchInput else { return .unavailable }
        startingCapture = true
        defer {
            startingCapture = false
            if stopRequested { stopCapture() }
        }
        return await switchInput(deviceUID)
    }

    private func stopCapture() {
        guard !didStopCapture else { return }
        didStopCapture = true
        deps.stopCapture()
    }

    func windowSampleCount() -> Int { window.count }

    func windowStartOffsetSamples() -> Int { windowStartSample }

    nonisolated func pendingSampleCount() -> Int { inbox.withLock { $0.pending.count } }

    nonisolated func setPaused(_ value: Bool) {
        paused.withLock { $0 = value }
    }

    nonisolated private func ingest(_ buffer: [Float]) -> Bool {
        guard !buffer.isEmpty, !paused.withLock({ $0 }) else { return false }
        let avgEnergy = AudioProcessor.calculateEnergy(of: buffer).avg
        levelMeter.record(AudioLevel.normalised(rms: avgEnergy), allZeros: buffer.withUnsafeBufferPointer(AudioLevel.isAllZeros))
        backlog.heard(buffer.count)
        let baseline = inbox.withLock { box -> Float in
            var lowest = Float.infinity
            for entry in box.energies.suffix(VoiceActivity.baselineBuffers) { lowest = min(lowest, entry.avg) }
            return lowest
        }
        let rel = AudioProcessor.calculateRelativeEnergy(of: buffer, relativeTo: baseline)
        inbox.withLock { box in
            box.pending.append(contentsOf: buffer)
            if let limit = box.limit, box.pending.count > limit.trimAbove {
                let excess = box.pending.count - limit.keep
                box.pending.removeFirst(excess)
                box.dropped += excess
                backlog.markDropped()
            }
            box.energies.append((rel: rel, avg: avgEnergy, samples: buffer.count))
            if box.energies.count > Self.maxEnergyEntries {
                box.energies.removeFirst(box.energies.count - Self.maxEnergyEntries)
            }
        }
        onEnergy(rel)
        return true
    }

    private func iterate(with decoder: Decoder) async throws {
        drainInbox()
        enforceWindowCap()
        let totalSamples = windowStartSample + window.count
        let newSamples = totalSamples - lastTranscribedTotal
        let newSeconds = Float(newSamples) / Float(config.sampleRate)
        guard newSamples >= Int((config.minNewAudioSeconds * Double(config.sampleRate)).rounded()) else {
            markWaitingForSpeech()
            return try await deps.tick()
        }
        // The audio a failed decode read still holds its voice, whatever came after it.
        if config.useVAD, failedDecodesInARow == 0, !voiceDetected(inNext: newSeconds) {
            backlog.decoded(through: totalSamples)
            markWaitingForSpeech()
            return try await deps.tick()
        }
        if let hearingAhead = decoder.hearingAhead {
            await hearingAhead(window, Double(windowStartSample) / Double(config.sampleRate), retainedFloorSeconds)
            // A stop during it leaves the new audio to the flush, which decodes it with the tail.
            if stopRequested { return }
        }
        let previousTotal = lastTranscribedTotal
        lastTranscribedTotal = totalSamples
        do {
            let confirmationsBefore = confirmations
            if try await transcribeWindow(with: decoder, yieldsToFinalFlush: true) {
                interruptedTotal = totalSamples
                lastTranscribedTotal = previousTotal
            } else {
                backlog.decoded(through: totalSamples)
                let wroteNothing = unconfirmedSegments.isEmpty && confirmations == confirmationsBefore
                unwrittenFrom = wroteNothing ? (unwrittenFrom ?? previousTotal) : nil
            }
            failedDecodesInARow = 0
        } catch {
            if stopRequested { lastTranscribedTotal = previousTotal }
            unwrittenFrom = unwrittenFrom ?? previousTotal
            failedDecodesInARow += 1
            throw error
        }
    }

    private func drainInbox() {
        let pending = inbox.withLock { box -> [Float] in
            let drained = box.pending
            box.pending.removeAll(keepingCapacity: true)
            return drained
        }
        window.append(contentsOf: pending)
    }

    // Audio still unconfirmed after maxWindowSeconds could only confirm with unbounded latency; dropping it keeps the eventual decode bounded when speech resumes.
    private func enforceWindowCap() {
        let excess = window.count - Int(config.maxWindowSeconds * Double(config.sampleRate))
        guard excess > 0 else { return }
        let newStart = Double(windowStartSample + excess) / Double(config.sampleRate)
        if failedDecodesInARow > 0 || unconfirmedSegments.contains(where: { Double($0.start) < newStart }) { backlog.markDropped() }
        window.removeFirst(excess)
        windowStartSample += excess
        lastTranscribedTotal = max(lastTranscribedTotal, windowStartSample)
        backlog.decoded(through: windowStartSample)
    }

    // The watermark can sit past a retained segment's start when timestamps regress; the next decode and the purge both have to stay behind whichever comes first.
    private var retainedFloorSeconds: Double {
        let retainedStart = unconfirmedSegments.map { Double($0.start) }.min() ?? .greatestFiniteMagnitude
        return min(Double(lastConfirmedEndSeconds), retainedStart)
    }

    /// True when a stop cut the decode short and its result was dropped.
    @discardableResult
    private func transcribeWindow(
        with decoder: Decoder,
        samples: [Float]? = nil,
        confirmAll: Bool = false,
        yieldsToFinalFlush: Bool = false
    ) async throws -> Bool {
        let decoded = samples ?? window
        let offsetSeconds = Double(windowStartSample) / Double(config.sampleRate)
        let decodedEndSeconds = Float(offsetSeconds + Double(decoded.count) / Double(config.sampleRate))
        confirmStaleSegments(decodedEnd: Double(decodedEndSeconds))
        let keepFrom = decodeFloorSeconds(decodedEnd: Double(decodedEndSeconds))
        let clipSeconds = decodeStartSeconds(keepFrom: keepFrom, windowStart: offsetSeconds, decodedEnd: Double(decodedEndSeconds))
        let confirmationsBefore = confirmations
        var options = decoder.options
        // clipTimestamps is window-relative; everything emitted from here back out must be absolute.
        options.clipTimestamps = [Float(max(0, clipSeconds - offsetSeconds))]
        // WhisperKit decodes no span shorter than windowClipTime (1 s): a stop must read the last word even so.
        if confirmAll { options.windowClipTime = 0 }
        let emitProgressPartials = unconfirmedSegments.isEmpty
        let onPartial = self.onPartial
        let compressionCheckWindow = config.compressionCheckWindow
        let stopSignal = self.stopSignal
        let decodeStarted = ContinuousClock.now
        decoding = true
        defer { decoding = false }
        // WhisperKit reports from low-priority tasks: one that runs after the result would put words already confirmed up again.
        let reports = OSAllocatedUnfairLock(initialState: true)
        let result = try await Self.$decodedFrom.withValue(offsetSeconds) {
            defer { reports.withLock { $0 = false } }
            return try await decoder.transcribe(decoded, options) { [options] progress in
                if yieldsToFinalFlush, self.stopInterruptsDecode() {
                    stopSignal.withLock { $0.interruptedDecode = true }
                    return false
                }
                if emitProgressPartials {
                    reports.withLock { if $0 { onPartial(progress.text.trimmingCharacters(in: .whitespaces)) } }
                }
                return Self.shouldStopEarly(
                    progress: progress,
                    options: options,
                    compressionCheckWindow: compressionCheckWindow
                )
            }
        }
        if yieldsToFinalFlush, stopSignal.withLock({ $0.interruptedDecode }) {
            return true
        }
        StopTrace.ended(.finalDecode, since: decodeStarted, [
            .audioSeconds: .seconds(Double(decodedEndSeconds) - max(offsetSeconds, clipSeconds)),
            .count: .int(result.segments.count), .language: .safe(LanguageToken(result.language)),
        ])
        currentText = ""
        let offset = Float(offsetSeconds)
        var segments = result.segments.map { segment -> TranscriptionSegment in
            var shifted = segment
            shifted.start += offset
            shifted.end += offset
            shifted.words = shifted.words?.map { word in
                var shiftedWord = word
                shiftedWord.start += offset
                shiftedWord.end += offset
                return shiftedWord
            }
            return shifted
        }
        if config.leftContextSeconds != nil {
            if clipSeconds < keepFrom { dropContextWords(from: &segments, keepFrom: keepFrom) }
            stripsWordTimings = !decoder.options.wordTimestamps
        }
        lastDecodeLanguage = result.language
        let before = Double(lastConfirmedEndSeconds)
        if confirmAll {
            if let last = segments.last, last.end > lastConfirmedEndSeconds {
                lastConfirmedEndSeconds = last.end
            }
            let lines = heardAtStop(segments, with: decoder)
            if !lines.isEmpty {
                let printed = await checked(
                    lines, before: before, after: nil, language: result.language, with: decoder, window: (decoded, offsetSeconds)
                )
                confirm(makeBatch(lines, printing: printed))
            }
            unconfirmedSegments = []
        } else if confirmCount(of: segments, decodedEnd: decodedEndSeconds) > 0 {
            let held = confirmCount(of: segments, decodedEnd: decodedEndSeconds)
            // Whisper timestamps sometimes regress: anything ending at or before the watermark was already delivered, and the purge math needs the watermark to only move forward.
            let confirmable = Array(segments.prefix(held).filter { $0.end > lastConfirmedEndSeconds })
            if let furthestEnd = confirmable.map(\.end).max() {
                let printed = await checked(
                    confirmable, before: before, after: segments.dropFirst(held).first.map { Double($0.start) },
                    language: result.language, with: decoder, window: (decoded, offsetSeconds)
                )
                // Whisper pads the window to 30 s, so an end past the audio actually decoded is a hallucinated timestamp: taking it would start the next decode beyond speech nobody has read yet.
                lastConfirmedEndSeconds = max(lastConfirmedEndSeconds, min(furthestEnd, decodedEndSeconds))
                confirm(makeBatch(confirmable, printing: printed))
            }
            unconfirmedSegments = Array(segments.dropFirst(held))
        } else {
            unconfirmedSegments = segments
        }
        updateHeldAnchor(confirmed: confirmations != confirmationsBefore)
        emitPartial()
        purgeConfirmedAudio()
        return false
    }

    private struct ConfirmedWord {
        var text: String
        var start: Double
        var end: Double
    }

    private func confirm(_ batch: ConfirmedAudioBatch) {
        var batch = batch
        if let last = batch.segments.last {
            lastConfirmedSegmentStart = Double(last.start)
            confirmedEndedSentence = last.text.trimmingCharacters(in: .whitespaces).last.map(ParakeetTranscriber.sentenceEnders.contains) ?? false
        }
        let words = batch.segments.flatMap(Self.decodedWords(of:)).compactMap { word -> ConfirmedWord? in
            let text = Self.comparable(Substring(word.text))
            return text.isEmpty ? nil : ConfirmedWord(text: text, start: Double(word.start), end: Double(word.end))
        }
        recentConfirmedWords = Array((recentConfirmedWords + words).suffix(Self.confirmedWordsKept))
        if stripsWordTimings { batch.segments = batch.segments.map { var bare = $0; bare.words = nil; return bare } }
        confirmations += 1
        onConfirmed(batch)
    }

    private static let confirmedWordsKept = 10
    private static let contextSegmentReachSeconds = 3.0
    private static let contextJitterSeconds = 0.16

    private static func comparable(_ word: Substring) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters)
    }

    private func decodeStartSeconds(keepFrom: Double, windowStart: Double, decodedEnd: Double) -> Double {
        guard let context = config.leftContextSeconds, !confirmedEndedSentence else { return keepFrom }
        var start = keepFrom - context
        if let segmentStart = lastConfirmedSegmentStart, segmentStart <= keepFrom, keepFrom - segmentStart <= Self.contextSegmentReachSeconds {
            start = segmentStart
        }
        let lowest = max(windowStart, config.maxDecodeSeconds.map { decodedEnd - $0 } ?? -.infinity)
        start = max(start, lowest)
        if let word = recentConfirmedWords.last(where: { $0.start <= start }), start < word.end {
            start = word.start >= lowest ? word.start : word.end
        }
        return min(keepFrom, start)
    }

    private struct DecodedWord {
        var text: String
        var start: Float
        var end: Float
    }

    private static func decodedWords(of segment: TranscriptionSegment) -> [DecodedWord] {
        let pieces = segment.text.split(whereSeparator: \.isWhitespace)
        if let words = segment.words, words.count == pieces.count {
            return zip(pieces, words).map { DecodedWord(text: String($0), start: $1.start, end: $1.end) }
        }
        let step = (segment.end - segment.start) / Float(max(1, pieces.count))
        return pieces.enumerated().map { index, piece in
            let start = segment.start + step * Float(index)
            return DecodedWord(text: String(piece), start: start, end: start + step)
        }
    }

    /// Index of the last decoded word in the longest run that equals the end of the confirmed words; the earliest run wins a tie.
    static func contextRunEnd(decoded: [String], confirmed: [String]) -> Int? {
        var best: (length: Int, end: Int)?
        for end in decoded.indices {
            for length in stride(from: min(end + 1, confirmed.count), through: 1, by: -1)
            where decoded[(end - length + 1)...end].elementsEqual(confirmed.suffix(length)) {
                if length > (best?.length ?? 0) { best = (length, end) }
                break
            }
        }
        return best?.end
    }

    /// The decode began inside confirmed text; this removes the words it heard again and keeps everything after them.
    private func dropContextWords(from segments: inout [TranscriptionSegment], keepFrom: Double) {
        guard !recentConfirmedWords.isEmpty else { return }
        let decoded = segments.map(Self.decodedWords(of:))
        let boundary = Float(keepFrom + Self.contextJitterSeconds)
        let heard = decoded.enumerated()
            .flatMap { segment, words in words.indices.map { (segment: segment, word: $0) } }
            .prefix { decoded[$0.segment][$0.word].start < boundary }
            .filter { !Self.comparable(Substring(decoded[$0.segment][$0.word].text)).isEmpty }
        let norms = heard.map { Self.comparable(Substring(decoded[$0.segment][$0.word].text)) }
        let heardBefore = heard.prefix { Double(decoded[$0.segment][$0.word].start + decoded[$0.segment][$0.word].end) / 2 < keepFrom }.count
        let aligned = Self.contextRunEnd(decoded: norms, confirmed: recentConfirmedWords.map(\.text))
        let clearlyBefore = Float(keepFrom - Self.contextJitterSeconds)
        let trusted = aligned.flatMap { end in heard[(end + 1)...].contains { decoded[$0.segment][$0.word].end <= clearlyBefore } ? nil : end }
        guard let runEnd = trusted ?? (heardBefore > 0 ? heardBefore - 1 : nil) else { return }
        let last = heard[runEnd]
        var kept = Array(segments.dropFirst(last.segment))
        let words = Array(decoded[last.segment].dropFirst(last.word + 1).drop { Self.comparable(Substring($0.text)).isEmpty && Double($0.start) < keepFrom })
        guard let first = words.first else {
            kept.removeFirst()
            segments = kept
            return
        }
        var trimmed = kept[0]
        trimmed.text = words.map(\.text).joined(separator: " ")
        trimmed.start = first.start
        let original = kept[0].words ?? []
        trimmed.words = original.count == decoded[last.segment].count ? Array(original.suffix(words.count)) : nil
        kept[0] = trimmed
        segments = kept
    }

    private func confirmCount(of segments: [TranscriptionSegment], decodedEnd: Float) -> Int {
        let held = max(0, segments.count - config.requiredSegmentsForConfirmation)
        guard let age = config.forceConfirmAfterSeconds else { return held }
        let cutoff = decodedEnd - Float(age)
        return max(held, segments.prefix { $0.end < cutoff }.count)
    }

    private func decodeFloorSeconds(decodedEnd: Double) -> Double {
        var floor = retainedFloorSeconds
        if let backoff = config.heldSegmentBackoffSeconds, let anchor = heldAnchorSeconds {
            floor = max(Double(lastConfirmedEndSeconds), anchor - backoff)
        }
        guard let maxDecode = config.maxDecodeSeconds else { return floor }
        return max(floor, decodedEnd - maxDecode)
    }

    /// Held-back segments the next decode could no longer reach: too old to wait for a successor, or before the part of the window it decodes.
    private func confirmStaleSegments(decodedEnd: Double) {
        guard let age = config.forceConfirmAfterSeconds, !unconfirmedSegments.isEmpty else { return }
        let reach = decodedEnd - (config.maxDecodeSeconds ?? .infinity)
        let (stale, kept) = unconfirmedSegments.reduce(into: ([TranscriptionSegment](), [TranscriptionSegment]())) { split, segment in
            if Double(segment.end) < decodedEnd - age || Double(segment.start) < reach {
                split.0.append(segment)
            } else {
                split.1.append(segment)
            }
        }
        guard !stale.isEmpty else { return }
        if let furthest = stale.map(\.end).max() {
            lastConfirmedEndSeconds = max(lastConfirmedEndSeconds, min(furthest, Float(decodedEnd)))
        }
        unconfirmedSegments = kept
        confirm(makeBatch(stale))
        updateHeldAnchor(confirmed: true)
    }

    /// The held start is taken where the segment was cut, so a later decode that drops its first word can't move the floor past it.
    private func updateHeldAnchor(confirmed: Bool) {
        guard let first = unconfirmedSegments.map({ Double($0.start) }).min() else {
            heldAnchorSeconds = nil
            return
        }
        if confirmed || heldAnchorSeconds == nil { heldAnchorSeconds = first }
    }

    /// The batch for `segments`, printing `printed` in their place when a check rewrote them; the audio slice stays theirs.
    private func makeBatch(_ segments: [TranscriptionSegment], printing printed: [TranscriptionSegment]) -> ConfirmedAudioBatch {
        var batch = makeBatch(segments)
        batch.segments = printed
        return batch
    }

    /// The decoder's check on lines about to confirm; lines it can't check, or fails on, print as decoded.
    private func checked(
        _ lines: [TranscriptionSegment], before: Double?, after: Double?, language: String?, with decoder: Decoder,
        window: (samples: [Float], start: Double)? = nil
    ) async -> [TranscriptionSegment] {
        guard let confirming = decoder.confirming, let language, !lines.isEmpty else { return lines }
        let started = ContinuousClock.now
        defer { StopTrace.ended(.check, since: started, [.count: .int(lines.count)]) }
        let samples = window?.samples ?? self.window
        let start = window?.start ?? Double(windowStartSample) / Double(config.sampleRate)
        do {
            return try await confirming(lines, ConfirmContext(window: samples, windowStart: start, language: language, before: before, after: after))
        } catch {
            if !(error is CancellationError) {
                ParolaLog.error(.streaming, "checking lines before they print failed", [.error: .error(error)])
            }
            return lines
        }
    }

    private func makeBatch(_ segments: [TranscriptionSegment]) -> ConfirmedAudioBatch {
        guard config.wantsConfirmedAudio,
              let earliestStart = segments.map(\.start).min(),
              let furthestEnd = segments.map(\.end).max() else {
            return ConfirmedAudioBatch(segments: segments, audioWindow: [], windowStartSeconds: 0)
        }
        let sampleRate = Double(config.sampleRate)
        let windowStart = Double(windowStartSample) / sampleRate
        let windowEnd = windowStart + Double(window.count) / sampleRate
        let sliceStart = max(windowStart, Double(earliestStart) - 0.5)
        let sliceEnd = min(windowEnd, Double(furthestEnd) + 0.5)
        let lowerBound = Int((sliceStart - windowStart) * sampleRate)
        let upperBound = min(window.count, Int((sliceEnd - windowStart) * sampleRate))
        guard lowerBound >= 0, lowerBound < upperBound else {
            return ConfirmedAudioBatch(segments: segments, audioWindow: [], windowStartSeconds: 0)
        }
        return ConfirmedAudioBatch(
            segments: segments,
            audioWindow: Array(window[lowerBound..<upperBound]),
            windowStartSeconds: sliceStart
        )
    }

    private func purgeConfirmedAudio() {
        let cutSeconds = retainedFloorSeconds - config.purgePadSeconds
        let cutSample = Int(cutSeconds * Double(config.sampleRate))
        let drop = min(max(0, cutSample - windowStartSample), window.count)
        guard drop > 0 else { return }
        window.removeFirst(drop)
        windowStartSample += drop
    }

    private func markWaitingForSpeech() {
        if currentText.isEmpty { currentText = Self.waitingForSpeech }
        emitPartial()
    }

    private func emitPartial() {
        let text: String
        if !unconfirmedSegments.isEmpty {
            text = ScriptSpacing.joined(unconfirmedSegments.map(\.text)).trimmingCharacters(in: .whitespaces)
        } else {
            text = currentText.trimmingCharacters(in: .whitespaces)
        }
        onPartial(text)
    }

    private static func shouldStopEarly(
        progress: TranscriptionProgress,
        options: DecodingOptions,
        compressionCheckWindow: Int
    ) -> Bool? {
        let currentTokens = progress.tokens
        if currentTokens.count > compressionCheckWindow {
            let checkTokens: [Int] = currentTokens.suffix(compressionCheckWindow)
            let compressionRatio = TextUtilities.compressionRatio(of: checkTokens)
            if compressionRatio > options.compressionRatioThreshold ?? 0.0 {
                return false
            }
        }
        if let avgLogprob = progress.avgLogprob, let logProbThreshold = options.logProbThreshold {
            if avgLogprob < logProbThreshold {
                return false
            }
        }
        return nil
    }
}
