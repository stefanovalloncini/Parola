import Foundation
import AVFoundation
import os
#if os(iOS)
import CoreML
#endif
@preconcurrency import WhisperKit

/// Labels a confirmed live-caption segment with a speaker.
///
/// Receives the segment plus the rolling audio buffer the streaming session has captured so far,
/// and the timeline offset that audio buffer starts at. Returns the speaker label to attach to the
/// segment, or nil to leave it unlabeled.
public protocol StreamingSpeakerLabeler: Sendable {
    func labelSpeaker(
        for segment: TranscriptSegment,
        audioWindow: ArraySlice<Float>,
        windowStartTime: TimeInterval,
        sampleRate: Double
    ) async -> String?
}

/// What a streaming session is for. Record takes need Whisper; dictation also runs on Parakeet; captions on any engine.
public enum StreamingPurpose: Sendable {
    case take
    case dictation
    case captions
}

/// Drives real-time microphone transcription with a windowed loop over WhisperKit's decoder.
///
/// Lifecycle:
/// ```
/// let session = StreamingTranscriptionSession()
/// let stream = try await session.start(options: opts)
/// for await event in stream { … }
/// await session.stop()
/// ```
///
/// One session = one capture. Construct a new one to record again.
public actor StreamingTranscriptionSession: StreamingTranscriber {
    typealias MakeDecoder = @Sendable (StreamingModelLease, TranscriptionOptions) throws -> StreamingRealtimeLoop.Decoder
    typealias FetchModel = @Sendable (_ model: String, _ progress: (@Sendable (Double) -> Void)?) async throws -> Void

    public let modelStore: ModelStore
    nonisolated let source: CaptionSource
    public nonisolated let purpose: StreamingPurpose
    nonisolated var deviceUID: String? { source.deviceUID }
    public nonisolated let levelMeter = LevelMeter()
    public nonisolated let backlog = LiveBacklog()

    private let modelCache: StreamingModelCache
    private let captureFor: @Sendable (CaptionSource) -> CaptionCapture
    private let makeDecoder: MakeDecoder
    private let fetchModel: FetchModel
    private let clock: any Clock<Duration>
    private var modelLease: StreamingModelLease?
    private var persister: StreamingAudioPersister?
    private var loop: StreamingRealtimeLoop?
    /// The loop a stop still waits on for the model, so a cancel can reach it.
    private var stoppingLoop: StreamingRealtimeLoop?
    private var stopWaiters: [CheckedContinuation<Void, Never>] = []
    private var captureStoppedLoop: StreamingRealtimeLoop?
    private var finalizingStop = false
    private var continuation: AsyncStream<StreamingEvent>.Continuation?
    private var segmentContinuation: AsyncStream<ConfirmedAudioBatch>.Continuation?
    private var consumerTask: Task<Void, Never>?
    private var streamerTask: Task<StreamingRealtimeLoop.Outcome, Never>?
    private var allConfirmed: [TranscriptSegment] = []
    private var nextSegmentID: Int = 0
    private var loadedModel: String?
    private var loadedEngine = EngineID.whisperKit
    private var optionsForRun: TranscriptionOptions?
    private var speakerLabeler: (any StreamingSpeakerLabeler)?
    private var failureAudioURL: URL?
    private var audioCutShort = false
    private var deniedText = FixedFailureText.microphoneNotStarted
    private var startedAt: ContinuousClock.Instant?
    private var pauseRequested = false
    private var capturePause: (@Sendable (Bool) async -> Void)?
    private var inputHandler: (@Sendable (MicInputChange) -> Void)?
    private var writeFailedHandler: (@Sendable (String) -> Void)?
    private var downloadFailedHandler: (@Sendable () -> Void)?
    private var mayFetchModel: (@Sendable () async -> Bool)?
    /// Finished by a stop, which a take holding on past a failed download waits for.
    private var stopHeard: AsyncStream<Void>.Continuation?
    nonisolated let persistAudio: Bool
    nonisolated let decodeSlot: StreamingDecodeSlot?

    public nonisolated func decodesThrough(_ serializer: DecodeSerializer) -> Bool {
        decodeSlot === serializer.slot
    }
    nonisolated let waitsForModelOnStop: Bool

    /// A take that persists audio, or one that asks to, keeps what it captured while the model loads: a stop then waits
    /// for the model and decodes it. Otherwise a stop during the load drops that audio.
    public init(
        modelStore: ModelStore = .shared, persistAudio: Bool = false, deviceUID: String? = nil,
        source: CaptionSource? = nil, waitsForModelOnStop: Bool = false, purpose: StreamingPurpose = .take,
        decodeSerializer: DecodeSerializer? = nil, captureMute: CaptureMute? = nil, wholeMacTap: Bool = false
    ) {
        self.init(
            modelStore: modelStore, persistAudio: persistAudio, source: source ?? .microphone(deviceUID: deviceUID),
            waitsForModelOnStop: waitsForModelOnStop, purpose: purpose, modelCache: .shared,
            decodeSlot: decodeSerializer?.slot, captureMute: captureMute, wholeMacTap: wholeMacTap
        )
    }

    init(
        modelStore: ModelStore = .shared,
        persistAudio: Bool = false,
        source: CaptionSource = .microphone(deviceUID: nil),
        waitsForModelOnStop: Bool = false,
        purpose: StreamingPurpose = .take,
        modelCache: StreamingModelCache,
        decodeSlot: StreamingDecodeSlot? = nil,
        captureMute: CaptureMute? = nil,
        wholeMacTap: Bool = false,
        capture: (@Sendable (CaptionSource) -> CaptionCapture)? = nil,
        makeDecoder: MakeDecoder? = nil,
        fetchModel: FetchModel? = nil,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.modelStore = modelStore
        self.persistAudio = persistAudio
        self.source = source
        self.purpose = purpose
        self.waitsForModelOnStop = persistAudio || waitsForModelOnStop
        self.modelCache = modelCache
        self.decodeSlot = decodeSlot
        self.captureFor = capture ?? { CaptionCapture.live($0, clock: clock, mute: captureMute, wholeMacTap: wholeMacTap) }
        self.makeDecoder = makeDecoder ?? { lease, options in try Self.decoder(over: lease, options: options, purpose: purpose) }
        self.fetchModel = fetchModel ?? Self.download(into: modelStore)
        self.clock = clock
    }

    private static func download(into store: ModelStore) -> FetchModel {
        { model, progress in
            guard !store.isInstalled(model) else { return }
            if await EngineRegistry.shared.registeredEngines().isEmpty {
                await ParolaCoreBootstrap.registerBuiltInEngines()
            }
            _ = try await store.download(variant: model, progress: progress)
        }
    }

    /// A take that keeps its audio records on past a failed download until it is stopped, and the failure is thrown then.
    private static func fetch(
        _ model: String, with fetch: FetchModel, progress: (@Sendable (Double) -> Void)?, holdingUntil stop: AsyncStream<Void>?,
        whenHolding: (@Sendable () -> Void)?
    ) async throws {
        do {
            try await fetch(model, progress)
        } catch {
            guard let stop, !(error is CancellationError) else { throw error }
            ParolaLog.error(.streaming, "model download failed, the take records on without it", [.error: .error(error)])
            whenHolding?()
            for await _ in stop {}
            throw error
        }
    }

    /// A decoder of our own over the borrowed model, so this session's logits filters never land on
    /// the cached kit. Every other member of its public surface derives from `model`.
    static func ownDecoder(borrowing shared: any TextDecoding, tokenizer: WhisperTokenizer) -> any TextDecoding {
        guard let shared = shared as? TextDecoder else { return shared }
        let own = TextDecoder()
        own.model = shared.model
        own.tokenizer = tokenizer
        own.isModelMultilingual = shared.isModelMultilingual
        return own
    }

    static func resolveInputDeviceID(uid: String?) -> DeviceID? {
        #if os(macOS)
        guard let uid, !uid.isEmpty else { return nil }
        return AudioDevices.deviceID(forUID: uid)
        #else
        return nil
        #endif
    }

    /// Starts the mic stream, then downloads the model if it isn't cached yet and loads it while it captures; returns an
    /// `AsyncStream` of events once the model is in, and what was said meanwhile is decoded first.
    ///
    /// The microphone TCC prompt is shown on first run; if the user denies, the stream closes with `.failed`.
    public func start(
        options: TranscriptionOptions,
        speakerLabeler: (any StreamingSpeakerLabeler)? = nil,
        downloadProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> AsyncStream<StreamingEvent> {
        guard loop == nil, modelLease == nil, streamerTask == nil else {
            ParolaLog.fault(.streaming, "start called while a session was already running")
            throw ParolaError.transcriptionFailed("session already started")
        }
        failureAudioURL = nil
        audioCutShort = false

        let modelName = options.model ?? ModelCatalog.fallbackModelID
        let engine = ModelCatalog.variant(id: modelName)?.engineID ?? .whisperKit
        if !ModelCatalog.canStream(id: modelName, for: purpose), let variant = ModelCatalog.variant(id: modelName) {
            ParolaLog.notice(.streaming, "engine \(variant.engineID) cannot stream")
            throw ParolaError.unsupportedForEngine(
                purpose == .dictation
                    ? "Dictation streams on Whisper and Parakeet models; \(variant.displayName) can't stream. Pick one of those and try again."
                    : "Live transcription runs on Whisper models; \(variant.displayName) can't stream. Pick a Whisper model and try again."
            )
        }
        if engine == .appleSpeech {
            throw ParolaError.unsupportedForEngine("Apple Speech captions run in their own session, not this one.")
        }
        if engine == .parakeet {
            try ParakeetStreamingDecoder.admit(options, model: modelName)
        } else {
            ParolaLog.info(
                .streaming, "streaming session starting on whisperkit",
                [.model: .safe(ModelToken(modelName))]
            )
        }
        let (stopped, stopHeard) = AsyncStream<Void>.makeStream()
        self.stopHeard = stopHeard
        let fetch = fetchModel
        let holdsOnFailedDownload = persistAudio ? stopped : nil
        let downloadFailed = downloadFailedHandler
        let mayFetchModel = mayFetchModel

        let capture = captureFor(source)
        deniedText = capture.deniedText
        capturePause = capture.setPaused
        if let inputHandler { capture.whenInputChanges?(inputHandler) }
        if pauseRequested { await capture.setPaused?(true) }
        let persister = persistAudio
            ? StreamingAudioPersister(sampleRate: Double(WhisperKit.sampleRate), filePrefix: Self.persistedAudioPrefix(for: purpose))
            : nil
        self.loadedModel = modelName
        self.loadedEngine = engine
        let stream = launch(
            options: options, speakerLabeler: speakerLabeler, persister: persister
        ) { [modelCache, modelStore] sink, confirmed in
            StreamingRealtimeLoop(
                configuration: Self.loopConfiguration(
                    engine: engine, wantsConfirmedAudio: speakerLabeler != nil, waitsForModelOnStop: waitsForModelOnStop,
                    purpose: purpose, keepsAudio: persister != nil, isFedByTake: capture.isFedByTake
                ),
                dependencies: .init(
                    requestPermission: capture.requestPermission,
                    startCapture: { ingest in
                        try await capture.start { buffer in
                            if ingest(buffer) {
                                persister?.append(buffer)
                            }
                        }
                    },
                    stopCapture: capture.stop,
                    interruptStart: capture.interruptStart,
                    whenCaptureEnds: Self.endRegistration(of: capture),
                    model: .loading { [weak self] in
                        if let stopped = holdsOnFailedDownload, let mayFetchModel, await !mayFetchModel() {
                            for await _ in stopped {}
                            try Task.checkCancellation()
                            throw StreamingRealtimeLoop.ModelDeclined()
                        }
                        try await Self.fetch(
                            modelName, with: fetch, progress: downloadProgress, holdingUntil: holdsOnFailedDownload,
                            whenHolding: downloadFailed
                        )
                        let lease = try await modelCache.borrow(modelName, store: modelStore)
                        guard let self else {
                            await lease.release()
                            throw CancellationError()
                        }
                        return try await self.decoder(holding: lease, options: options)
                    },
                    tick: { try await Task.sleep(nanoseconds: 100_000_000) },
                    restartCapture: capture.restart,
                    switchInput: capture.switchInput
                ),
                levelMeter: levelMeter,
                backlog: backlog,
                clock: clock,
                onPartial: { sink.handlePartial(text: $0) },
                onEnergy: { sink.handleEnergy(last: $0) },
                onConfirmed: { confirmed.yield($0) }
            )
        }
        return try await streamOnceDecoding(stream)
    }

    private static func endRegistration(
        of capture: CaptionCapture
    ) -> (@Sendable (_ handler: @escaping @Sendable (any Error) -> Void) -> Void)? {
        guard let register = capture.whenEnded else { return nil }
        return { handler in register { handler(CaptionCaptureError(text: $0)) } }
    }

    static func loopConfiguration(
        engine: EngineID, wantsConfirmedAudio: Bool, waitsForModelOnStop: Bool, purpose: StreamingPurpose = .captions,
        keepsAudio: Bool = false, isFedByTake: Bool = false
    ) -> StreamingRealtimeLoop.Configuration {
        var configuration = StreamingRealtimeLoop.Configuration(
            wantsConfirmedAudio: wantsConfirmedAudio, waitsForModelOnStop: waitsForModelOnStop
        )
        configuration.outlivesFailedDecodes = purpose == .take && keepsAudio || isFedByTake
        // Half a minute or more of nothing but failures is no hiccup: the live text ends, and the window says so.
        if isFedByTake { configuration.failedDecodesAllowed = 30 }
        if engine == .parakeet {
            configuration.requiredSegmentsForConfirmation = 1
            configuration.forceConfirmAfterSeconds = 8
            configuration.maxDecodeSeconds = purpose == .dictation ? nil : 15
            configuration.leftContextSeconds = 2
            configuration.purgePadSeconds = 3.5
            configuration.heldSegmentBackoffSeconds = 0.08
            configuration.minNewAudioSeconds = 0.7
            configuration.unwrittenVoiceSeconds = nil
        }
        return configuration
    }

    /// Hands the stream over once decodes can run or a stop ends the take first; a cancel, a failed load, or a capture that ended before any decode throws instead, so a caller never shows a take that isn't listening.
    private func streamOnceDecoding(_ stream: AsyncStream<StreamingEvent>) async throws -> AsyncStream<StreamingEvent> {
        guard let loop, let streamerTask else { return stream }
        var decoding = false
        for await _ in loop.decoderReady { decoding = true }
        if Task.isCancelled {
            await cancel()
            throw CancellationError()
        }
        if decoding { return stream }
        switch await streamerTask.value {
        case .cancelled: throw CancellationError()
        case .modelFailed(let error):
            await stopFinished()
            throw error
        case .stopped, .stoppedWithoutModel: return stream
        case .permissionDenied: throw StreamingCaptureFailed(text: deniedText)
        case .failed(let error): throw StreamingCaptureFailed(text: EngineFailure.takeText(for: error))
        }
    }

    /// Keeps the borrowed model with the take, so teardown returns it however the take ends.
    func decoder(
        holding lease: StreamingModelLease, options: TranscriptionOptions
    ) throws -> StreamingRealtimeLoop.Decoder {
        modelLease = lease
        let decoder = try makeDecoder(lease, options)
        guard let slot = decodeSlot else { return decoder }
        let transcribe = decoder.transcribe
        var confirming: StreamingRealtimeLoop.Confirming?
        if let check = decoder.confirming {
            confirming = { lines, context in try await slot.run { try await check(lines, context) } }
        }
        var hearingAhead: StreamingRealtimeLoop.HearAhead?
        if let hear = decoder.hearingAhead {
            hearingAhead = { window, start, printedEnd in _ = try? await slot.run { await hear(window, start, printedEnd) } }
        }
        return StreamingRealtimeLoop.Decoder(
            options: decoder.options,
            transcribe: { samples, decodeOptions, progress in
                try await slot.run { try await transcribe(samples, decodeOptions, progress) }
            },
            confirming: confirming,
            hearingAhead: hearingAhead
        )
    }

    static func decoder(
        over lease: StreamingModelLease, options: TranscriptionOptions, purpose: StreamingPurpose
    ) throws -> StreamingRealtimeLoop.Decoder {
        switch lease.payload {
        case .whisper: try whisperDecoder(over: lease, options: options, hearsAhead: purpose == .dictation)
        case .parakeet: try ParakeetStreamingDecoder.over(lease: lease, options: options, clampsToModelWindow: purpose != .dictation)
        }
    }

    static func liveDecodingOptions(for options: TranscriptionOptions) -> DecodingOptions {
        DecodingOptions(
            verbose: options.verbose,
            task: options.task == .translate ? .translate : .transcribe,
            language: options.language,
            detectLanguage: options.language == nil,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: options.wordTimestamps
        ).applying(options.whisperDecoding)
    }

    /// `hearsAhead` hears turns while the person goes on, for a Stop that waits on the check; captions check as they go.
    static func whisperDecoder(
        over lease: StreamingModelLease, options: TranscriptionOptions, hearsAhead: Bool = false
    ) throws -> StreamingRealtimeLoop.Decoder {
        let modelName = lease.modelName
        guard case .whisper(let shared) = lease.payload else {
            throw EngineFailure.wrongModel(engine: "Whisper")
        }
        let kit = shared.kit
        guard let tokenizer = kit.tokenizer else {
            ParolaLog.error(
                .streaming, "tokenizer was nil after model load",
                [.model: .safe(ModelToken(modelName))]
            )
            throw ParolaError.modelLoadFailed(modelName, underlying: "The model has no tokenizer.")
        }

        var decoding = liveDecodingOptions(for: options)
        // Decoding for this session only: logits filters are per-run state and the cached kit's
        // decoder is shared with every other session borrowing the same model.
        let own = ownDecoder(borrowing: kit.textDecoder, tokenizer: tokenizer)
        let heardWindows = WindowLanguages()
        var textDecoder: any TextDecoding = GreedyLanguageDecoder(
            wrapping: own, hearing: options.language == nil ? .detections(heardWindows) : nil
        )
        textDecoder.logitsFilters = applyInitialPrompt(
            options.initialPrompt,
            to: &decoding,
            tokenizer: tokenizer,
            isModelMultilingual: textDecoder.isModelMultilingual
        )
        let encoder = RecentEncodings(wrapping: kit.audioEncoder)
        // Only this session's loop decodes with it, one window at a time, and the kit parts it holds are only read (see `SharedWhisperKit`).
        nonisolated(unsafe) let transcriber = WindowNotingTask(
            noting: heardWindows,
            currentTimings: TranscriptionTimings(),
            progress: Progress(),
            audioEncoder: encoder,
            featureExtractor: kit.featureExtractor,
            segmentSeeker: kit.segmentSeeker,
            textDecoder: textDecoder,
            tokenizer: tokenizer
        )
        let transcribe: StreamingRealtimeLoop.Transcribe = { samples, decodeOptions, progress in
            // The decoder holds the lease too, so a session dropped mid-take can't let the shared encoder unload under a decode.
            defer { withExtendedLifetime(lease) {} }
            return try await Self.withLiveComputePolicy {
                try await transcriber.run(audioArray: samples, decodeOptions: decodeOptions, callback: progress)
            }
        }
        let rescuing = BlankFallbackRescue.rescuing(transcribe)
        guard decoding.language == nil, decoding.task == .transcribe, textDecoder.isModelMultilingual else {
            return StreamingRealtimeLoop.Decoder(options: decoding, transcribe: rescuing)
        }
        let heardSinceConfirm = OSAllocatedUnfairLock(initialState: HeardDecodes())
        let heardOptions = decoding
        let detect = LanguageSwitches.detector(
            featureExtractor: kit.featureExtractor, encoder: encoder, decoder: own
        )
        let heardDetect: LanguageSwitches.Detect = { samples in
            defer { withExtendedLifetime(lease) {} }
            return try await Self.withLiveComputePolicy { try await detect(samples) }
        }
        let hearingAhead: StreamingRealtimeLoop.HearAhead = { window, start, printedEnd in
            let rate = Double(WhisperKit.sampleRate)
            guard let from = heardSinceConfirm.withLock({ $0.hearingAhead(from: max(start, printedEnd)) }),
                  let turn = TurnChange.finishedTurn(in: window, from: Int(((from - start) * rate).rounded())),
                  let probabilities = try? await heardDetect(Array(window[turn])), !probabilities.isEmpty else { return }
            let inTake = start + Double(turn.lowerBound) / rate...start + Double(turn.upperBound) / rate
            heardSinceConfirm.withLock { $0.heardAhead(WindowLanguages.Heard(text: "", probabilities: probabilities, inTake: inTake)) }
        }
        return StreamingRealtimeLoop.Decoder(
            options: decoding,
            transcribe: { samples, decodeOptions, progress in
                _ = heardWindows.drain()
                let result = try await rescuing(samples, decodeOptions, progress)
                let text = result.segments.map(\.text).joined()
                let windows = heardWindows.drain().map { window in
                    var window = window
                    window.text = text
                    return window
                }
                if let language = Self.language(heardOver: windows) { result.language = language }
                let language = result.language
                heardSinceConfirm.withLock { $0.decoded(language, text: text, windows: windows) }
                return result
            },
            confirming: { lines, context in
                let printedEnd = Double(lines.map(\.end).max() ?? 0)
                let (candidates, windows) = heardSinceConfirm.withLock {
                    ($0.confirming(as: context.language), $0.printing(through: printedEnd))
                }
                let speaks = LanguageSwitches.spokenLanguages.union([context.language])
                guard candidates != nil || speaks.count > 1 else { return lines }
                return try await Self.heard(
                    lines, in: context, among: candidates ?? speaks, hearsLines: candidates != nil, windows: windows,
                    options: heardOptions, detect: heardDetect
                ) { samples, options in
                    try await rescuing(samples, options, { _ in nil }).segments
                }
            },
            hearingAhead: hearsAhead ? hearingAhead : nil
        )
    }

    /// WhisperKit labels a decode with its last window's language, and a last window of a second of noise can be heard
    /// as a language nobody speaks: an Italian decode came out "ru", and its check took the Italian for a turn in another
    /// language. The language heard over most of the decode's audio.
    static func language(heardOver windows: [WindowLanguages.Heard]) -> String? {
        var seconds: [String: Double] = [:]
        for window in windows {
            guard let language = window.language, let span = window.inTake else { continue }
            seconds[language, default: 0] += span.upperBound - span.lowerBound
        }
        return seconds.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    /// What a live take's decodes heard since its last lines printed. The window a line sits in holds everything not yet
    /// printed, and Whisper hears a window mostly by how it starts, so a window that came out sure of one language can
    /// still hold a turn in another; the decodes before it, over the same audio, then came out in that other language.
    struct HeardDecodes: Sendable {
        private var windows: [WindowLanguages.Heard] = []
        private var languages: Set<String> = []
        /// Every window the decodes since lines last printed heard, with where it was in the take.
        private var placed: [WindowLanguages.Heard] = []
        private var lastLanguage: String?
        /// Where in the take the turns heard ahead end.
        private var heardAheadTo = -Double.infinity
        /// A decode can come out in a language nobody speaks over noise; only these are heard for.
        private let speaks: Set<String>

        init(speaks: Set<String> = LanguageSwitches.spokenLanguages) {
            self.speaks = speaks
        }

        /// A decode that came out as a word or two was mostly silence, which Whisper hears as anything: an Italian
        /// dictation's first second came out empty and English, and the Stop then heard every line for nothing.
        mutating func decoded(_ language: String, text: String, windows: [WindowLanguages.Heard]) {
            self.windows = windows
            lastLanguage = language
            for window in windows where window.inTake != nil && !placed.contains(where: { $0.inTake == window.inTake }) {
                placed.append(window)
            }
            placed = Array(placed.suffix(Self.placedKept))
            guard text.split(whereSeparator: \.isWhitespace).count >= LanguageSwitches.minimumWindowWords else { return }
            languages.insert(language)
        }

        /// The languages to hear the lines about to print among, or nil when nothing put the decode's language in doubt.
        mutating func confirming(as language: String) -> Set<String>? {
            defer { languages = [language] }
            var candidates = LanguageSwitches.doubtful(windows, decodedAs: language, speaks: speaks) ?? []
            let others = languages.intersection(speaks).subtracting([language])
            if !others.isEmpty { candidates.formUnion(others.union([language])) }
            return candidates.count > 1 ? candidates : nil
        }

        /// The windows heard since lines last printed, for the lines about to print, which end at `end`; only those
        /// wholly after them are kept.
        mutating func printing(through end: Double) -> [WindowLanguages.Heard] {
            defer { placed.removeAll { ($0.inTake?.lowerBound ?? end) < end } }
            return placed
        }

        /// Where to hear a finished turn from, while the decodes since lines last printed leave their language in doubt;
        /// nil when nothing does. In a take in one language this costs nothing.
        func hearingAhead(from start: Double) -> Double? {
            guard let lastLanguage else { return nil }
            var inDoubt = LanguageSwitches.doubtful(windows, decodedAs: lastLanguage, speaks: speaks) != nil
            inDoubt = inDoubt || !languages.intersection(speaks).subtracting([lastLanguage]).isEmpty
            return inDoubt ? max(start, heardAheadTo) : nil
        }

        mutating func heardAhead(_ turn: WindowLanguages.Heard) {
            placed.append(turn)
            placed = Array(placed.suffix(Self.placedKept))
            heardAheadTo = max(heardAheadTo, turn.inTake?.upperBound ?? heardAheadTo)
        }

        private static let placedKept = 32
    }

    /// A decode's lines heard for their language over its window, or only the turns it skipped between them without
    /// `hearsLines`; the window's seconds are the take's.
    static func heard(
        _ lines: [TranscriptionSegment],
        in context: StreamingRealtimeLoop.ConfirmContext,
        among candidates: Set<String>,
        hearsLines: Bool = true,
        windows: [WindowLanguages.Heard] = [],
        options: DecodingOptions,
        detect: LanguageSwitches.Detect,
        decode: @escaping LanguageSwitches.Decode
    ) async throws -> [TranscriptionSegment] {
        let offset = Float(context.windowStart)
        let heardWindows = windows.compactMap { window in
            window.inTake.map {
                LanguageSwitches.HeardWindow(
                    start: $0.lowerBound - context.windowStart, end: $0.upperBound - context.windowStart, probabilities: window.probabilities
                )
            }
        }
        func moved(_ line: TranscriptionSegment, by seconds: Float) -> TranscriptionSegment {
            var line = line
            line.start += seconds
            line.end += seconds
            line.words = line.words?.map { word in
                var word = word
                word.start += seconds
                word.end += seconds
                return word
            }
            return line
        }
        let heard = try await LanguageSwitches.heard(
            lines.map { moved($0, by: -offset) }, in: context.window, decodedAs: context.language, among: candidates,
            hearsLines: hearsLines, bounds: (context.before.map { $0 - context.windowStart }, context.after.map { $0 - context.windowStart }),
            windows: heardWindows, options: options, detect: detect, decode: decode
        )
        return heard.map { moved($0, by: offset) }
    }

    /// The sampler runs its softmax and argmax as MLTensor ops, which use the GPU unless told otherwise; iOS refuses the GPU to a locked phone.
    nonisolated(nonsending) static func withLiveComputePolicy<R>(_ body: sending () async throws -> R) async rethrows -> R {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            return try await withMLTensorComputePolicy(.cpuOnly, body)
        }
        return try await body()
        #else
        try await body()
        #endif
    }

    /// Runs a take on a loop the caller builds, so tests can drive it without a model.
    func launch(
        options: TranscriptionOptions,
        speakerLabeler: (any StreamingSpeakerLabeler)?,
        persister: StreamingAudioPersister?,
        modelLease: StreamingModelLease? = nil,
        makeLoop: (EventSink, AsyncStream<ConfirmedAudioBatch>.Continuation) -> StreamingRealtimeLoop
    ) -> AsyncStream<StreamingEvent> {
        let (stream, cont) = AsyncStream<StreamingEvent>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let (segStream, segCont) = AsyncStream<ConfirmedAudioBatch>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let loop = makeLoop(EventSink(continuation: cont), segCont)
        loop.setPaused(pauseRequested)

        self.modelLease = modelLease
        self.persister = persister
        if let writeFailedHandler { persister?.whenWriteFails(writeFailedHandler) }
        self.optionsForRun = options
        self.loop = loop
        self.startedAt = .now
        self.continuation = cont
        self.segmentContinuation = segCont
        self.speakerLabeler = speakerLabeler

        consumerTask = Task { [weak self] in
            for await batch in segStream {
                await self?.appendConfirmed(batch)
            }
        }

        streamerTask = Task { [weak self] in
            let outcome = await loop.run()
            guard let self else { cont.finish(); return outcome }
            switch outcome {
            case .stopped, .stoppedWithoutModel, .permissionDenied:
                await self.handleStreamerEndedWithoutStop()
            case .cancelled:
                await self.finishStream(failure: nil)
            case .modelFailed:
                await self.finishStream(failure: nil, keepingAudio: true)
            case .failed(let error):
                await self.handleStreamerFailure(error)
            }
            return outcome
        }

        return stream
    }

    /// The loop's intake decides for the file as well: what it takes is written, so the two never drift apart.
    public func setPaused(_ paused: Bool) async {
        pauseRequested = paused
        loop?.setPaused(paused)
        await capturePause?(paused)
    }

    public func whenInputChanges(_ handler: @escaping @Sendable (MicInputChange) -> Void) async {
        inputHandler = handler
    }

    public func whenWriteFails(_ handler: @escaping @Sendable (String) -> Void) async {
        writeFailedHandler = handler
        persister?.whenWriteFails(handler)
    }

    public func whenDownloadFails(_ handler: @escaping @Sendable () -> Void) async {
        downloadFailedHandler = handler
    }

    public func askBeforeModel(_ mayFetch: @escaping @Sendable () async -> Bool) async {
        mayFetchModel = mayFetch
    }

    /// Only a microphone take restarts: Mac audio carries on over a sleep and one that ended by itself is told as it is today.
    public func restartCapture() async throws {
        guard case .microphone = source else { return }
        try await loop?.restartCapture()
    }

    /// Only a microphone take moves its input.
    public func switchInput(to deviceUID: String?) async -> MicSwitchOutcome {
        guard case .microphone = source, let loop else { return .unavailable }
        return await loop.switchInput(to: deviceUID)
    }

    /// Stops the mic stream and returns; ``stop()`` then flushes the tail, so the next take can record meanwhile.
    public func stopCapturing() async {
        guard let loop else { return }
        self.loop = nil
        stoppingLoop = loop
        captureStoppedLoop = loop
        await loop.stop()
        stopHeard?.finish()
    }

    /// Stops the mic stream, flushes a final transcript, and finishes the stream.
    public func stop() async {
        let stoppedAt = ContinuousClock.now
        await stopCapturing()
        guard captureStoppedLoop != nil else { return }
        captureStoppedLoop = nil
        finalizingStop = true
        defer {
            finalizingStop = false
            endStopping()
        }
        // The run task performs the final tail flush after its loop exits; cancelling
        // it here would kill that decode. Confirmed batches from the flush must drain
        // through the consumer before the stream finishes.
        let outcome = await streamerTask?.value
        segmentContinuation?.finish()
        await consumerTask?.value
        StopTrace.log(.drained, since: stoppedAt)
        var modelRan = true
        switch outcome {
        case .modelFailed?:
            await beforeKeepingFailedAudio?()
            // start() throws the load failure, so the audio waits in recordingAudioURL() rather than in a .finished nobody reads.
            if let kept = await persister?.finish() { failureAudioURL = kept }
            continuation?.finish()
            await teardown()
            return
        case .cancelled?:
            await persister?.discard()
            continuation?.finish()
            await teardown()
            return
        case .stoppedWithoutModel?:
            modelRan = false
        default:
            break
        }

        var started = ContinuousClock.now
        let recordedURL = await persister?.finish()
        StopTrace.log(.savedAudio, since: started)
        if persister?.droppedAudio == true {
            continuation?.yield(.warning("The recorder fell behind, so the saved audio has gaps."))
        }
        audioCutShort = persister?.writeFailed == true
        started = .now
        let finalTranscript = await finishedTranscript(recordedURL: recordedURL, modelRan: modelRan)
        StopTrace.log(.finished, since: started, [.count: .int(finalTranscript.segments.count)])
        continuation?.yield(.finished(finalTranscript))
        continuation?.finish()
        await teardown()
    }

    /// A take no model ran on is stamped with no model name, which callers keep as not transcribed rather than as no speech.
    func finishedTranscript(recordedURL: URL?, modelRan: Bool = true) async -> Transcript {
        await Self.finishedTake(
            segments: allConfirmed, options: optionsForRun, modelName: modelRan ? loadedModel ?? "unknown" : "", audioURL: recordedURL,
            engine: loadedEngine
        )
    }

    /// A live take's confirmed segments as they are saved, finished the way a file run is. An
    /// interrupted take goes through this too, so it reads like one that was stopped.
    public static func finishedTake(
        segments: [TranscriptSegment],
        options: TranscriptionOptions?,
        modelName: String,
        audioURL: URL?,
        engine: EngineID = .whisperKit
    ) async -> Transcript {
        var raw = Transcript(
            segments: segments,
            language: finalLanguage(for: segments, options: options),
            modelName: modelName,
            sourceURL: audioURL,
            durationSeconds: audioURL.flatMap(audioLength(of:)) ?? segments.last?.end
        )
        // A live take isn't checked for its language, so one told it can't say it was right.
        let knowsOnlyEnglish = ModelCatalog.staticCapabilities(forID: modelName)?.supportedLanguages.isEnglishOnly == true
        if engine == .whisperKit, options?.language != nil || knowsOnlyEnglish { raw.isLanguageConfirmed = false }
        return await TranscriptFinisher.finish(
            raw, engine: engine, options: options ?? TranscriptionOptions(), audioURL: audioURL
        )
    }

    /// How long the take's file runs: a live take ends after its last words, often well after.
    static func audioLength(of url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0, file.fileFormat.sampleRate > 0 else { return nil }
        return Double(file.length) / file.fileFormat.sampleRate
    }

    /// Ends the take without the final decode and deletes its audio; no `.finished` is sent.
    public func cancel() async {
        let capturedLoop = loop == nil && !finalizingStop ? captureStoppedLoop : nil
        if capturedLoop != nil {
            captureStoppedLoop = nil
            defer { endStopping() }
            await cancelStoppedCapture(of: capturedLoop)
            return
        }
        guard let loop else {
            if let stopping = stoppingLoop {
                await cancelWaitingStop(of: stopping)
            }
            return
        }
        self.loop = nil
        await loop.cancel()
        // A decode already in flight would otherwise run to the end before the loop sees the cancel.
        streamerTask?.cancel()
        _ = await streamerTask?.value
        segmentContinuation?.finish()
        consumerTask?.cancel()
        await consumerTask?.value
        await persister?.discard()
        continuation?.finish()
        await teardown()
    }

    private func cancelStoppedCapture(of loop: StreamingRealtimeLoop?) async {
        await loop?.cancel()
        streamerTask?.cancel()
        _ = await streamerTask?.value
        segmentContinuation?.finish()
        consumerTask?.cancel()
        await consumerTask?.value
        await persister?.discard()
        continuation?.finish()
        await teardown()
    }

    /// A stop still waiting for the model ends as a cancel would: its audio goes and no `.finished` is sent.
    private func cancelWaitingStop(of stopping: StreamingRealtimeLoop) async {
        await stopping.cancel()
        streamerTask?.cancel()
        consumerTask?.cancel()
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            if stoppingLoop === stopping {
                stopWaiters.append(waiter)
            } else {
                waiter.resume()
            }
        }
    }

    /// Test seam: runs in a waiting stop just before it finalizes a failed take's audio.
    var beforeKeepingFailedAudio: (@Sendable () async -> Void)?

    func setBeforeKeepingFailedAudio(_ hook: (@Sendable () async -> Void)?) {
        beforeKeepingFailedAudio = hook
    }

    /// A stop that is waiting on the same failed load finalizes the audio; the caller must not see the failure before that.
    private func stopFinished() async {
        guard stoppingLoop != nil else { return }
        await withCheckedContinuation { stopWaiters.append($0) }
    }

    private func endStopping() {
        stoppingLoop = nil
        let waiters = stopWaiters
        stopWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// What a finished take is stamped with: the language the run was pinned to, else what the
    /// text reads as, else "auto" — so a mic take reads like the same audio transcribed from a file.
    static func finalLanguage(for segments: [TranscriptSegment], options: TranscriptionOptions?) -> String {
        options?.language ?? TextLanguageGuess.dominantLanguage(of: segments) ?? "auto"
    }

    /// A dictation's audio is scratch no sweep may bring back into the Library as a recovered take.
    static func persistedAudioPrefix(for purpose: StreamingPurpose) -> String {
        purpose == .dictation ? RecordingScratch.dictationPrefix : "parola-recording"
    }

    /// The take's on-disk audio: the in-flight file while recording, or the file a
    /// failure left behind. `nil` when the session doesn't persist audio.
    public func recordingAudioURL() async -> URL? {
        persister?.url ?? failureAudioURL
    }

    public func audioWasCutShort() async -> Bool { audioCutShort }

    private func handleStreamerFailure(_ error: Error) async {
        ParolaLog.error(.streaming, "streaming failed", failureFields(error))
        await finishStream(failure: EngineFailure.takeText(for: error))
    }

    private func failureFields(_ error: any Error) -> [LogField: LogValue] {
        var fields: [LogField: LogValue] = [.error: .error(error)]
        if let startedAt { fields[.elapsed] = .duration(startedAt.duration(to: .now)) }
        return fields
    }

    // The loop returns without failing when it can't capture (e.g. denied mic); if stop() didn't drive that return (loop still set), surface a failure so the consumer doesn't wait forever.
    private func handleStreamerEndedWithoutStop() async {
        if loop != nil { ParolaLog.error(.streaming, "streaming loop ended without a stop request") }
        await finishStream(failure: deniedText)
    }

    private func finishStream(failure: String?, keepingAudio: Bool = false) async {
        guard loop != nil else { return }
        if failure != nil || keepingAudio {
            // Keep the take on disk and publish its URL before the .failed event lands,
            // so a consumer reacting to the event can't read it mid-finish (actor reentrancy).
            failureAudioURL = await persister?.finish()
        } else {
            await persister?.discard()
        }
        segmentContinuation?.finish()
        await consumerTask?.value
        if let failure { continuation?.yield(.failed(failure)) }
        continuation?.finish()
        await teardown()
    }

    private func teardown() async {
        stopHeard?.finish()
        stopHeard = nil
        levelMeter.reset()
        continuation = nil
        segmentContinuation = nil
        consumerTask = nil
        streamerTask = nil
        loop = nil
        startedAt = nil
        let lease = modelLease
        modelLease = nil
        persister = nil
        speakerLabeler = nil
        pauseRequested = false
        capturePause = nil
        await lease?.release()
    }

    func appendConfirmed(_ batch: ConfirmedAudioBatch) async {
        for seg in batch.segments {
            var mapped = WhisperSegmentMapping.segment(seg, id: nextSegmentID)
            guard !mapped.text.isEmpty else { continue }
            nextSegmentID += 1
            if let labeler = speakerLabeler,
               let label = await labelSpeaker(for: mapped, in: batch, with: labeler) {
                mapped.speaker = label
            }
            allConfirmed.append(mapped)
            continuation?.yield(.confirmed(mapped))
        }
    }

    func labelSpeaker(
        for segment: TranscriptSegment,
        in batch: ConfirmedAudioBatch,
        with labeler: any StreamingSpeakerLabeler
    ) async -> String? {
        guard !batch.audioWindow.isEmpty else { return nil }
        let sampleRate = Double(WhisperKit.sampleRate)
        let batchStart = batch.windowStartSeconds
        let batchEnd = batchStart + Double(batch.audioWindow.count) / sampleRate
        let windowPadding = IncrementalSpeakerLabeler.padding
        let windowStartTime = max(batchStart, segment.start - windowPadding)
        let windowEndTime = min(batchEnd, segment.end + windowPadding)
        guard windowEndTime > windowStartTime else { return nil }
        let startIndex = Int((windowStartTime - batchStart) * sampleRate)
        let endIndex = min(batch.audioWindow.count, Int((windowEndTime - batchStart) * sampleRate))
        guard startIndex >= 0, startIndex < endIndex else { return nil }
        return await labeler.labelSpeaker(
            for: segment,
            audioWindow: batch.audioWindow[startIndex..<endIndex],
            windowStartTime: windowStartTime,
            sampleRate: sampleRate
        )
    }
}

// MARK: - Event dedupe

/// Dedupes the loop's partial-text and energy readings into `StreamingEvent`s.
final class EventSink: Sendable {
    private struct State {
        var lastPartial = ""
        var lastVoiceActive: Bool?
    }

    let continuation: AsyncStream<StreamingEvent>.Continuation
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(continuation: AsyncStream<StreamingEvent>.Continuation) {
        self.continuation = continuation
    }

    func handlePartial(text: String) {
        let text = SpokenText.withoutBlankMarker(text)
        let changed = state.withLock { state -> Bool in
            guard text != state.lastPartial else { return false }
            state.lastPartial = text
            return true
        }
        guard changed, !text.isEmpty else { return }
        continuation.yield(.partial(text: text))
    }

    func handleEnergy(last: Float?) {
        guard let last else { return }
        let voice = last > 0.05
        let changed = state.withLock { state -> Bool in
            guard state.lastVoiceActive != voice else { return false }
            state.lastVoiceActive = voice
            return true
        }
        guard changed else { return }
        continuation.yield(.voiceActivity(active: voice))
    }
}
