import Foundation
import ParolaCore
import ParolaDictation

actor MicDictationRecorder: DictationRecorder {
    struct Settings: Sendable {
        var model: String?
        var language: String?
        var initialPrompt: String?
        var deviceUID: String?
        var streamingEnabled: Bool
        var workflows: [String: [DictationWorkflow]]
        var keepsAudio = false
    }

    private let defaults: Settings
    private let workflowResolver: (@Sendable ([String: [DictationWorkflow]]) async -> ResolvedWorkflow?)?
    private let downloadProgress: (@Sendable (Double) -> Void)?
    private var partialContinuations: [UUID: AsyncStream<String>.Continuation] = [:]

    private let fallbackSession: TranscriptionSession
    private let clock: any Clock<Duration>
    private let makeStreamingSession: (@Sendable (_ deviceUID: String?, _ serializer: DecodeSerializer) -> any StreamingTranscriber)?
    /// Test seam: the microphone the streaming-off path records from; nil opens the real one, or a fixture.
    private let makeFallbackSource: (@Sendable (_ deviceUID: String?) async -> any LiveAudioSource)?
    private let decodeSerializer = DecodeSerializer()
    private let warmFallbackModel: @Sendable (String) async -> Void
    private let chooseModel: @Sendable (_ picked: String, _ language: String?) -> DictationModelChoice
    private let onRunEnded: (@Sendable () -> Void)?
    private let onModelBroken: (@Sendable (String) -> Void)?
    private let captureMute: CaptureMute?

    private var capturing: (id: UUID, take: MicTake)?
    private var takeEndHandler: (@Sendable (String) -> Void)?
    private var newestReleased: UUID?

    init(
        model: String?,
        language: String?,
        initialPrompt: String? = nil,
        deviceUID: String? = nil,
        streamingEnabled: Bool = true,
        workflows: [String: [DictationWorkflow]] = [:],
        session: TranscriptionSession? = nil,
        onRunEnded: (@Sendable () -> Void)? = nil,
        onModelBroken: (@Sendable (String) -> Void)? = nil,
        workflowResolver: (@Sendable ([String: [DictationWorkflow]]) async -> ResolvedWorkflow?)? = nil,
        downloadProgress: (@Sendable (Double) -> Void)? = nil,
        clock: any Clock<Duration> = ContinuousClock(),
        makeStreamingSession: (@Sendable () -> any StreamingTranscriber)? = nil,
        makeSerializedSession: (@Sendable (String?, DecodeSerializer) -> any StreamingTranscriber)? = nil,
        warmFallbackModel: (@Sendable (String) async -> Void)? = nil,
        chooseModel: (@Sendable (String, String?) -> DictationModelChoice)? = nil,
        captureMute: CaptureMute? = nil,
        makeFallbackSource: (@Sendable (_ deviceUID: String?) async -> any LiveAudioSource)? = nil
    ) {
        self.makeFallbackSource = makeFallbackSource
        defaults = Settings(
            model: model, language: language, initialPrompt: initialPrompt, deviceUID: deviceUID,
            streamingEnabled: streamingEnabled, workflows: workflows
        )
        let fallbackSession = session ?? TranscriptionSession()
        self.fallbackSession = fallbackSession
        self.onRunEnded = onRunEnded
        self.onModelBroken = onModelBroken
        self.warmFallbackModel = warmFallbackModel ?? { await fallbackSession.prewarm(modelName: $0) }
        self.chooseModel = chooseModel ?? { ModelCatalog.dictationModel(picked: $0, language: $1) }
        self.workflowResolver = workflowResolver
        self.downloadProgress = downloadProgress
        self.clock = clock
        self.captureMute = captureMute
        if let makeSerializedSession {
            self.makeStreamingSession = makeSerializedSession
        } else if let makeStreamingSession {
            self.makeStreamingSession = { @Sendable _, _ in makeStreamingSession() }
        } else {
            self.makeStreamingSession = nil
        }
    }

    func start() async throws {
        try await start(settings: defaults)
    }

    func start(configuration: DictationPipelineConfiguration) async throws {
        try await start(settings: Settings(
            model: configuration.modelName, language: configuration.language,
            initialPrompt: configuration.initialPrompt, deviceUID: configuration.deviceUID,
            streamingEnabled: configuration.streamingEnabled, workflows: configuration.workflows,
            keepsAudio: configuration.keepsAudio
        ))
    }

    private func start(settings: Settings) async throws {
        guard capturing == nil else {
            ParolaLog.fault(.dictation, "dictation recorder asked to start while a take is capturing")
            throw ParolaError.transcriptionFailed("A take is already recording.")
        }
        let id = UUID()
        let take = MicTake(
            settings: settings,
            workflowResolver: workflowResolver,
            downloadProgress: downloadProgress,
            fallbackSession: fallbackSession,
            clock: clock,
            makeStreamingSession: makeStreamingSession,
            makeFallbackSource: makeFallbackSource,
            decodeSerializer: decodeSerializer,
            warmFallbackModel: warmFallbackModel,
            chooseModel: chooseModel,
            onRunEnded: onRunEnded,
            captureMute: captureMute,
            onPartial: { [weak self] text in await self?.broadcastPartial(text, from: id) },
            onEnded: { [weak self] reason in await self?.takeEnded(id, because: reason) }
        )
        capturing = (id, take)
        do {
            try await take.begin()
        } catch {
            if capturing?.id == id { capturing = nil }
            throw presented(error)
        }
    }

    func whenTakeEnds(_ handler: @escaping @Sendable (String) -> Void) async {
        takeEndHandler = handler
    }

    /// Only the take still capturing tells the coordinator; one already released ends with its own stop.
    private func takeEnded(_ id: UUID, because reason: String) {
        guard capturing?.id == id else { return }
        ParolaLog.notice(.dictation, "a dictation take's capture ended by itself")
        takeEndHandler?(reason)
    }

    private func presented(_ error: any Error) -> any Error {
        if !(error is CancellationError) {
            ParolaLog.error(.dictation, "dictation recorder failed", [.error: .error(error)])
        }
        if let broken = AppModel.modelThatFailedToLoad(error) { onModelBroken?(broken) }
        return FailureText.presented(error)
    }

    func stopCapture() async throws -> DictationTake {
        guard let (id, take) = capturing else { return DictationTake(finalize: { "" }) }
        capturing = nil
        newestReleased = id
        do {
            let finalize = try await take.stopCapture()
            return DictationTake(
                finalize: { do { return try await finalize() } catch { throw await self.presented(error) } },
                discard: { await take.discard() },
                details: { await take.details() }
            )
        } catch {
            throw presented(error)
        }
    }

    func stopAndTranscribe() async throws -> String {
        try await stopCapture().finalize()
    }

    func stopAndDiscard() async {
        guard let (_, take) = capturing else { return }
        capturing = nil
        await take.discard()
    }

    func levelMeter() async -> LevelMeter? {
        await capturing?.take.levelMeter()
    }

    func partials() -> AsyncStream<String> {
        AsyncStream { continuation in
            let id = UUID()
            partialContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                Task { await self.removePartialContinuation(id) }
            }
        }
    }

    func transcriptionOptions() -> TranscriptionOptions {
        MicTake.options(for: defaults, language: defaults.language)
    }

    static func makeDefaultSession(
        clock: any Clock<Duration>, deviceUID: String?, serializer: DecodeSerializer, captureMute: CaptureMute? = nil,
        persistAudio: Bool = false
    ) -> any StreamingTranscriber {
        StreamingTranscriberFactory.make(
            clock: clock, deviceUID: deviceUID, persistAudio: persistAudio, purpose: .dictation, decodeSerializer: serializer,
            captureMute: captureMute
        )
    }

    /// Dictation audio is scratch: it goes once read or given up on. Only a file named for dictation, never a test fixture.
    static func discardScratch(_ url: URL) {
        guard url.lastPathComponent.hasPrefix(RecordingScratch.dictationPrefix + "-") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func removePartialContinuation(_ id: UUID) {
        partialContinuations.removeValue(forKey: id)
    }

    private func broadcastPartial(_ text: String, from id: UUID) {
        guard capturing?.id == id || (capturing == nil && newestReleased == id) else { return }
        for continuation in partialContinuations.values {
            continuation.yield(text)
        }
    }
}

private actor MicTake {
    private let settings: MicDictationRecorder.Settings
    private let workflowResolver: (@Sendable ([String: [DictationWorkflow]]) async -> ResolvedWorkflow?)?
    private let downloadProgress: (@Sendable (Double) -> Void)?
    private let fallbackSession: TranscriptionSession
    private let clock: any Clock<Duration>
    private let makeStreamingSession: (@Sendable (String?, DecodeSerializer) -> any StreamingTranscriber)?
    private let makeFallbackSource: (@Sendable (String?) async -> any LiveAudioSource)?
    private let decodeSerializer: DecodeSerializer
    private let warmFallbackModel: @Sendable (String) async -> Void
    private let chooseModel: @Sendable (String, String?) -> DictationModelChoice
    private let onRunEnded: (@Sendable () -> Void)?
    private let captureMute: CaptureMute?
    private let onPartial: @Sendable (String) async -> Void
    private let onEnded: @Sendable (String) async -> Void

    private var effectiveLanguage: String?
    private var effectiveModel: String?
    private var fallbackSource: (any LiveAudioSource)?
    private var stoppedFallbackURL: URL?
    private var startingSession: Task<AsyncStream<StreamingEvent>, any Error>?
    private var streamingSession: (any StreamingTranscriber)?
    private var streamingConsumer: Task<Void, Never>?
    private var streamingSegments: [TranscriptSegment] = []
    private var streamingPartial = ""
    private var streamingFailure: String?
    private var finishedTranscript: Transcript?
    private var keptAudio: URL?
    private var endedEarly = false
    private var isDiscarded = false
    private var isStarting = false
    private var discardRequested = false

    init(
        settings: MicDictationRecorder.Settings,
        workflowResolver: (@Sendable ([String: [DictationWorkflow]]) async -> ResolvedWorkflow?)?,
        downloadProgress: (@Sendable (Double) -> Void)?,
        fallbackSession: TranscriptionSession,
        clock: any Clock<Duration>,
        makeStreamingSession: (@Sendable (String?, DecodeSerializer) -> any StreamingTranscriber)?,
        makeFallbackSource: (@Sendable (String?) async -> any LiveAudioSource)?,
        decodeSerializer: DecodeSerializer,
        warmFallbackModel: @escaping @Sendable (String) async -> Void,
        chooseModel: @escaping @Sendable (String, String?) -> DictationModelChoice,
        onRunEnded: (@Sendable () -> Void)?,
        captureMute: CaptureMute?,
        onPartial: @escaping @Sendable (String) async -> Void,
        onEnded: @escaping @Sendable (String) async -> Void
    ) {
        self.settings = settings
        self.effectiveLanguage = settings.language
        self.effectiveModel = settings.model
        self.chooseModel = chooseModel
        self.workflowResolver = workflowResolver
        self.downloadProgress = downloadProgress
        self.fallbackSession = fallbackSession
        self.clock = clock
        self.makeStreamingSession = makeStreamingSession
        self.makeFallbackSource = makeFallbackSource
        self.decodeSerializer = decodeSerializer
        self.warmFallbackModel = warmFallbackModel
        self.onRunEnded = onRunEnded
        self.captureMute = captureMute
        self.onPartial = onPartial
        self.onEnded = onEnded
    }

    static func options(for settings: MicDictationRecorder.Settings, language: String?) -> TranscriptionOptions {
        TranscriptionOptions(
            model: settings.model,
            language: language,
            task: .transcribe,
            initialPrompt: settings.initialPrompt
        )
    }

    private var useStreaming: Bool {
        guard settings.streamingEnabled, let model = effectiveModel else { return false }
        return ModelCatalog.canStream(id: model, for: .dictation)
    }

    private func options() -> TranscriptionOptions {
        var options = Self.options(for: settings, language: effectiveLanguage)
        options.model = effectiveModel
        return options
    }

    private func resolveModel() {
        guard let picked = settings.model else { return }
        let choice = chooseModel(picked, effectiveLanguage)
        effectiveModel = choice.model
        if choice.replacedParakeet {
            ParolaLog.notice(.dictation, "dictation language not on Parakeet, using Whisper")
        }
    }

    private func resolveLanguageOverride() async {
        guard let resolver = workflowResolver else {
            effectiveLanguage = settings.language
            return
        }
        let resolved = await resolver(settings.workflows)
        if let override = resolved?.language, !override.isEmpty {
            effectiveLanguage = override
        } else {
            effectiveLanguage = settings.language
        }
    }

    func begin() async throws {
        isStarting = true
        defer { isStarting = false }
        await resolveLanguageOverride()
        resolveModel()
        if discardRequested { throw CancellationError() }
        if useStreaming {
            try await startStreaming()
        } else {
            try await startFallback()
        }
    }

    func levelMeter() -> LevelMeter? {
        streamingSession?.levelMeter ?? fallbackSource?.levelMeter
    }

    func details() -> DictationTakeDetails {
        let audio = keptAudio
        keptAudio = nil
        let model = finishedTranscript?.modelName
        return DictationTakeDetails(
            audioURL: audio, model: model.flatMap { $0.isEmpty ? nil : $0 } ?? effectiveModel, language: effectiveLanguage,
            endedEarly: endedEarly
        )
    }

    private func keepAudio(_ url: URL?) {
        guard settings.keepsAudio, let url else { return }
        if isDiscarded {
            MicDictationRecorder.discardScratch(url)
        } else {
            keptAudio = url
        }
    }

    func discard() async {
        isDiscarded = true
        if let kept = keptAudio {
            keptAudio = nil
            MicDictationRecorder.discardScratch(kept)
        }
        // Before any session or file exists, the start under way sees this and never opens the mic.
        if isStarting, streamingSession == nil, fallbackSource == nil { discardRequested = true }
        startingSession?.cancel()
        if let session = streamingSession {
            await session.cancel()
            await streamingConsumer?.value
            streamingConsumer = nil
            streamingSession = nil
            streamingSegments = []
            streamingPartial = ""
            streamingFailure = nil
            return
        }
        if let url = stoppedFallbackURL {
            stoppedFallbackURL = nil
            MicDictationRecorder.discardScratch(url)
            return
        }
        guard let source = fallbackSource else { return }
        fallbackSource = nil
        // prepare() is the only way to stop capture; the finalized take is thrown away
        // unread, so no model load or transcription happens on this path.
        do {
            MicDictationRecorder.discardScratch(try await source.prepare())
        } catch let cut as CaptureInterrupted {
            MicDictationRecorder.discardScratch(cut.url)
        } catch {}
    }

    func stopCapture() async throws -> @Sendable () async throws -> String {
        if let session = streamingSession {
            await session.stopCapturing()
            return { try await self.finishStreaming(session) }
        }
        guard let source = fallbackSource else { return { "" } }
        fallbackSource = nil
        let url: URL
        do {
            url = try await source.prepare()
        } catch let cut as CaptureInterrupted {
            stoppedFallbackURL = cut.url
            return { try await self.transcribeCut(cut) }
        }
        stoppedFallbackURL = url
        return { try await self.transcribeFallback(url) }
    }

    /// A take whose file stopped saving partway, as on a full disk: what was saved still lands, and only a take that gave nothing fails.
    private func transcribeCut(_ cut: CaptureInterrupted) async throws -> String {
        do {
            let text = try await transcribeFallback(cut.url)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                endedEarly = true
                return text
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {}
        throw PresentedFailure(message: FailureText.dictationCut(cut, audioKept: keptAudio != nil))
    }

    private func startStreaming() async throws {
        let session = makeStreamingSession?(settings.deviceUID, decodeSerializer)
            ?? MicDictationRecorder.makeDefaultSession(
                clock: clock, deviceUID: settings.deviceUID, serializer: decodeSerializer, captureMute: captureMute,
                persistAudio: settings.keepsAudio
            )
        streamingSegments = []
        streamingPartial = ""
        streamingFailure = nil

        streamingSession = session

        let events: AsyncStream<StreamingEvent>
        let takeOptions = options()
        let progress = downloadProgress
        // Its own task, so a discard during a first-press model download cancels the download too.
        let starting = Task { try await session.start(options: takeOptions, speakerLabeler: nil, downloadProgress: progress) }
        startingSession = starting
        defer { startingSession = nil }
        do {
            events = try await withTaskCancellationHandler {
                try await starting.value
            } onCancel: {
                starting.cancel()
            }
        } catch {
            streamingSession = nil
            throw error
        }
        // A discard that landed during the load already cancelled the session.
        guard streamingSession != nil else { throw CancellationError() }

        streamingConsumer = Task { [weak self] in
            for await event in events {
                await self?.handleStreaming(event)
            }
        }
    }

    private func finishStreaming(_ session: any StreamingTranscriber) async throws -> String {
        guard streamingSession != nil else { return "" }
        await session.stop()
        await streamingConsumer?.value
        streamingConsumer = nil
        streamingSession = nil
        let failure = streamingFailure
        streamingFailure = nil
        if settings.keepsAudio {
            keepAudio(finishedTranscript?.sourceURL)
            if keptAudio == nil, failure != nil { keepAudio(await session.recordingAudioURL()) }
        }
        let text = combinedText().trimmingCharacters(in: .whitespacesAndNewlines)
        // Keep whatever was confirmed before a mid-stream failure; throw only when it ate everything. A microphone that went
        // away with nothing heard lands as an empty take, which the coordinator words itself.
        if let failure, text.isEmpty, failure != FixedFailureText.microphoneStoppedSending {
            throw ParolaError.transcriptionFailed(failure)
        }
        return text
    }

    private func handleStreaming(_ event: StreamingEvent) async {
        switch event {
        case .partial(let text):
            // The live loop's waiting line stands in for words not heard yet: kept, it went into the field with the take.
            streamingPartial = text == LiveCaptionsState.waitingPlaceholder ? "" : text
            await onPartial(combinedText())
        case .confirmed(let segment):
            streamingSegments.append(segment)
            streamingPartial = ""
            await onPartial(combinedText())
        case .failed(let message):
            streamingFailure = message
            await onEnded(message)
        case .finished(let transcript):
            finishedTranscript = transcript
        case .voiceActivity, .warning:
            break
        }
    }

    private func combinedText() -> String {
        let confirmed = streamingSegments.map(\.text).joined(separator: " ")
        if streamingPartial.isEmpty { return confirmed }
        if confirmed.isEmpty { return streamingPartial }
        return confirmed + " " + streamingPartial
    }

    private func rejectLanguageBeforeCapture() throws {
        guard let model = effectiveModel, let language = effectiveLanguage,
              ModelCatalog.variant(id: model)?.engineID == .parakeet,
              ModelCatalog.staticCapabilities(forID: model)?.supportedLanguages.allows(language) == false
        else { return }
        let label = ModelCatalog.variant(id: model)?.displayName ?? model
        throw ParolaError.unsupportedForEngine("\(label) does not support \"\(language)\"")
    }

    private func startFallback() async throws {
        guard fallbackSource == nil else { return }
        try rejectLanguageBeforeCapture()
        if let model = effectiveModel {
            let warm = warmFallbackModel
            Task { await warm(model) }
        }
        let mic: any LiveAudioSource
        if let makeFallbackSource {
            mic = await makeFallbackSource(settings.deviceUID)
        } else {
            mic = await LiveAudioSourceFactory.makeMicrophone(
                deviceUID: settings.deviceUID, clock: clock, filePrefix: RecordingScratch.dictationPrefix, captureMute: captureMute
            )
        }
        if discardRequested { throw CancellationError() }
        let onEnded = onEnded
        await mic.whenCaptureEnds { Task { await onEnded(FixedFailureText.microphoneStoppedSending) } }
        try await mic.start(within: MicDeadline.start)
        if discardRequested {
            await mic.cancel()
            throw CancellationError()
        }
        fallbackSource = mic
    }

    private func transcribeFallback(_ url: URL) async throws -> String {
        stoppedFallbackURL = nil
        defer {
            if settings.keepsAudio { keepAudio(url) } else { MicDictationRecorder.discardScratch(url) }
            onRunEnded?()
        }
        let transcript = try await fallbackSession.transcribe(
            source: FileAudioSource(url: url),
            options: options(),
            downloadProgress: downloadProgress
        )
        finishedTranscript = transcript
        return transcript.text
    }
}
