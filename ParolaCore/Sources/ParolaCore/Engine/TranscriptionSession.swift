import AVFoundation
import Foundation
import os

/// Top-level orchestrator. Resolves the right `Transcriber` for the selected model via the
/// shared `EngineRegistry`, manages model loading, and emits transcription events.
///
/// Idle-unload: the diarizer is released after a short fixed idle; the active transcriber
/// stays warm until `idleTimeout` seconds of inactivity or memory pressure, then the next
/// transcribe call transparently reloads. Pressure during a run unloads when the run ends.
/// An infinite `idleTimeout` keeps the model until pressure or an explicit unload; zero unloads it after each run.
public actor TranscriptionSession {
    public let modelStore: ModelStore
    public var idleTimeout: TimeInterval

    private let registry: EngineRegistry
    private let managedConfiguration: ManagedConfiguration
    let diarizer: DiarizationService
    private let diarizerIdleTimeout: TimeInterval = 60
    private let clock: any Clock<Duration>
    private var transcriber: (any Transcriber)?
    private var transcriberEngineID: EngineID?
    private var transcriberIsMock = false
    private var modelIdle = IdleUnloadTimer()
    private var diarizerIdle = IdleUnloadTimer()
    private var pressureSource: (any DispatchSourceMemoryPressure)?
    private let observesMemoryPressure: Bool
    private var activeRun: Int?
    private var unloadWhenRunEnds = false
    private var lastRunID = 0
    private var transcribeWaiters: [CheckedContinuation<Void, Never>] = []
    private var diarizeStep: DiarizeStep?
    /// How long speaker detection may go without moving on before the run lands with no speakers.
    private var speakerQuietLimit: Duration = .seconds(180)
    private var speakerClock: any Clock<Duration> = ContinuousClock()
    private var modelsWithEarlierCopiesHandled: Set<String> = []
    private var earlierCopiesCleanup: Task<Void, Never>?
    private var readabilityProbe: ReadabilityProbe = { FileAudioSource(url: $0).synchronousDuration() }
    private var folderPermission = FolderPermission.system
    private var trackSilence: AudioTrackChoice.SilenceProbe?
    private var trackCopier: AudioTrackCopy.Maker?
    private var keptCopiesFolder: URL?
    private var keepsTracksToPlay: Bool
    private var sweptKeptCopies = false
    private var cloudTransport: any CloudHTTPTransport = URLSessionCloudTransport()
    private var cloudClock: any Clock<Duration> = ContinuousClock()

    /// How long the readability probe waits before the file counts as out of reach.
    let fileReadDeadline: Duration
    let fileReadClock: any Clock<Duration>

    /// How long a cancelled run has to unwind before its slot is taken away from it.
    private let abandonGrace: Duration
    private let keepAwake: KeepAwake
    let ffmpegPath: @Sendable () -> String?

    static let defaultFFmpegPath: @Sendable () -> String? = {
        #if os(macOS)
        MediaConversion.ffmpegPath()
        #else
        nil
        #endif
    }

    typealias DiarizeStep = @Sendable (Transcript, URL, Int?) async throws -> Transcript
    typealias ReadabilityProbe = @Sendable (URL) -> Double?

    public init(
        modelStore: ModelStore = .shared,
        registry: EngineRegistry = .shared,
        idleTimeout: TimeInterval = 600,
        clock: any Clock<Duration> = ContinuousClock(),
        managedConfiguration: ManagedConfiguration = .shared,
        fileReadDeadline: Duration = FileReadDeadline.header,
        abandonGrace: Duration = .seconds(5),
        observesMemoryPressure: Bool = true,
        keepsTracksToPlay: Bool = false
    ) {
        self.init(
            modelStore: modelStore,
            registry: registry,
            idleTimeout: idleTimeout,
            clock: clock,
            managedConfiguration: managedConfiguration,
            fileReadDeadline: fileReadDeadline,
            abandonGrace: abandonGrace,
            fileReadClock: SuspendingClock(),
            observesMemoryPressure: observesMemoryPressure,
            keepsTracksToPlay: keepsTracksToPlay
        )
    }

    /// The file-read deadlines keep their own clock, so a test clock driving them never counts the idle timers, or the reverse.
    init(
        modelStore: ModelStore = .shared,
        registry: EngineRegistry = .shared,
        idleTimeout: TimeInterval = 600,
        clock: any Clock<Duration> = ContinuousClock(),
        managedConfiguration: ManagedConfiguration = .shared,
        fileReadDeadline: Duration = FileReadDeadline.header,
        abandonGrace: Duration = .seconds(5),
        fileReadClock: any Clock<Duration>,
        observesMemoryPressure: Bool = true,
        keepAwake: KeepAwake = .system,
        ffmpegPath: @escaping @Sendable () -> String? = TranscriptionSession.defaultFFmpegPath,
        keepsTracksToPlay: Bool = false
    ) {
        self.keepsTracksToPlay = keepsTracksToPlay
        self.keepAwake = keepAwake
        self.ffmpegPath = ffmpegPath
        self.observesMemoryPressure = observesMemoryPressure
        self.modelStore = modelStore
        self.diarizer = DiarizationService(store: modelStore)
        self.registry = registry
        self.idleTimeout = idleTimeout
        self.clock = clock
        self.managedConfiguration = managedConfiguration
        self.fileReadDeadline = fileReadDeadline
        self.fileReadClock = fileReadClock
        self.abandonGrace = abandonGrace
    }

    /// Transcribes from an AudioSource. Downloads the requested model on demand.
    public func transcribe(
        source: any AudioSource,
        options: TranscriptionOptions,
        downloadProgress: (@Sendable (Double) -> Void)? = nil,
        partialHandler: (@Sendable (String) -> Void)? = nil,
        progressHandler: (@Sendable (Double) -> Void)? = nil,
        stageHandler: (@Sendable (TranscribeStage) -> Void)? = nil,
        preparingHandler: (@Sendable (Double) -> Void)? = nil,
        workProfileHandler: (@Sendable (VoicedProfile) -> Void)? = nil,
        linesHandler: (@Sendable ([LiveLine]) -> Void)? = nil
    ) async throws -> Transcript {
        try await transcribe(
            source: source, options: options, downloadProgress: downloadProgress, partialHandler: partialHandler,
            progressHandler: progressHandler, stageHandler: stageHandler, preparingHandler: preparingHandler,
            workProfileHandler: workProfileHandler, linesHandler: linesHandler, keepsReadCopy: nil
        )
    }

    /// `keepsReadCopy` is handed the converted or decoded copy the engine read, when it read one, and the copy is then the caller's to discard.
    func transcribe(
        source: any AudioSource,
        options: TranscriptionOptions,
        downloadProgress: (@Sendable (Double) -> Void)? = nil,
        partialHandler: (@Sendable (String) -> Void)? = nil,
        progressHandler: (@Sendable (Double) -> Void)? = nil,
        stageHandler: (@Sendable (TranscribeStage) -> Void)? = nil,
        preparingHandler: (@Sendable (Double) -> Void)? = nil,
        workProfileHandler: (@Sendable (VoicedProfile) -> Void)? = nil,
        linesHandler: (@Sendable ([LiveLine]) -> Void)? = nil,
        keepsReadCopy: (@Sendable (URL) -> Void)?
    ) async throws -> Transcript {
        // Whole runs are serialized: interleaved calls would swap each other's transcriber out via
        // ensureTranscriber's unload and cross-wire the partial/progress callbacks. The exception
        // is a run abandoned after a cancel — its engine may still emit, so callers stamp their
        // handlers with a run of their own and drop what arrives late.
        let runID = try await acquireTranscribeSlot()
        defer { releaseTranscribeSlot(runID) }
        let awake = keepAwake.hold("Transcribing")
        defer { awake.end() }

        installPressureSourceIfNeeded()
        await ensureBootstrap()
        var options = options
        if managedConfiguration.requireEnglishOnly, options.language == nil {
            options.language = "en"
        }
        let modelName = options.cloud?.service.model ?? options.model ?? defaultModelName(for: options)
        try Task.checkCancellation()

        let variant = options.cloud == nil ? ModelCatalog.variant(id: modelName) : nil
        let engineID = options.cloud == nil ? variant?.engineID ?? .whisperKit : CloudTranscriber.engineID
        // Whisper reads only its own codes: a region tag or a typo would otherwise come back as an empty transcript.
        if engineID == .whisperKit || engineID == .cloud, let typed = options.language {
            if typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                options.language = nil
            } else if let code = WhisperLanguages.code(for: typed) {
                options.language = code
            } else {
                throw ParolaError.unsupportedForEngine(FixedFailureText.unknownWhisperLanguage(typed))
            }
        }
        // An English-only model on auto language used to run per-chunk detection it can't act on;
        // pin it to English instead of leaving the run ambiguous. The frontends warn about this
        // themselves, since only they know whether to print it or show it inline.
        if options.language == nil, ModelCatalog.staticCapabilities(forID: modelName)?.supportedLanguages.isEnglishOnly == true {
            options.language = "en"
        }

        let capabilities = try await validate(options: options, engineID: engineID, variant: variant)
        options = Self.supportedOptions(options, capabilities: capabilities, engineID: engineID)
        let startedAt = ContinuousClock.now
        ParolaLog.info(
            .models, "transcribe starting on \(engineID)",
            [.model: .safe(ModelToken(modelName))]
        )

        let speakerModels = options.diarize && diarizeStep == nil ? await diarizer.fetchAhead() : nil
        // One read decides both the download and the engine that runs, so the two can't disagree.
        let mock = await registry.mock(for: engineID)
        if mock == nil, engineID != .cloud, !modelStore.isInstalled(modelName) {
            _ = try await modelStore.download(
                variant: modelName, progress: downloadProgress, registry: registry
            )
        }
        try Task.checkCancellation()
        // The user's wait starts here, after any download: loading the model is part of it.
        let engineStartedAt = ContinuousClock.now
        cancelIdleTimer()
        // Rearm on every exit: a throw below (incl. cancellation) would otherwise leave the
        // loaded model resident with no idle timer until the next successful run. An abandoned
        // run no longer owns the slot, and its timers would outlive whatever took it over.
        defer { if activeRun == runID { scheduleIdleUnload() } }
        let activeTranscriber = try await ensureTranscriber(for: engineID, mock: mock)
        try await load(modelName, on: activeTranscriber, isMock: mock != nil)
        try Task.checkCancellation()

        // Converting a video can take longer than loading the model, so the wait is named before it starts.
        let stageRelay = StageRelay(stageHandler)
        stageRelay.report(.preparingAudio)
        let prepared = try await source.prepare()
        try Task.checkCancellation()
        var handedOver: URL?
        // On a clock of its own: a test clock that drives the readability gate below never times this one out first.
        let sniffed = await withTaskCancellationHandler { [fileReadDeadline] in
            await BoundedFileRead.run(deadline: fileReadDeadline, clock: SuspendingClock()) { MediaSniff.correctedExtension(for: prepared) }
        } onCancel: {
            Task { await self.abandonIfCancelledRunStalls(runID) }
        }
        guard case .done(let corrected) = sniffed else {
            try Task.checkCancellation()
            ParolaLog.error(.models, "file read timed out before the engine ran", [.model: .safe(ModelToken(modelName))])
            throw await folderPermission.timedOutRead(of: prepared, clock: fileReadClock)
        }
        let named = corrected.flatMap { Self.contentNamedLink(to: prepared, extension: $0) }
        defer { if let named, named != handedOver { Self.discardConverted(named) } }
        let media = named ?? prepared
        let converted = try await openableCopy(of: media)
        defer { if let converted, converted != handedOver { Self.discardConverted(converted) } }
        let opened = converted ?? media
        func original(_ url: URL) -> URL { url == named ? prepared : url }
        // The file is proved openable here, off the actor and on a deadline, rather than inside an
        // engine that would park in the same uninterruptible open() with the transcribe slot held.
        // The gate itself can run its full deadline, so a cancel during it arms the same abandon
        // the engine call uses rather than leaving the next run queued behind a stopped one.
        let probe = await withTaskCancellationHandler { [readabilityProbe] in
            await BoundedFileRead.run(deadline: fileReadDeadline, clock: fileReadClock) { readabilityProbe(opened) }
        } onCancel: {
            Task { await self.abandonIfCancelledRunStalls(runID) }
        }
        guard case .done(let probedDuration) = probe else {
            try Task.checkCancellation()
            ParolaLog.error(
                .models, "file read timed out before the engine ran",
                [.model: .safe(ModelToken(modelName))]
            )
            throw await folderPermission.timedOutRead(of: original(opened), clock: fileReadClock)
        }
        let played = converted == nil
            ? try await withTaskCancellationHandler { [options] in
                try await playedTracks(of: media, chosen: options.audioTrack)
            } onCancel: {
                Task { await self.abandonIfCancelledRunStalls(runID) }
            }
            : nil
        let tracksCopy = played?.copy
        defer { if let tracksCopy, tracksCopy.url != handedOver { Self.discardConverted(tracksCopy.url) } }
        let audioURL = tracksCopy?.url ?? opened
        let readDuration = tracksCopy?.seconds ?? probedDuration
        let checked = try await withTaskCancellationHandler {
            try await checkedSound(of: audioURL, engineID: engineID, duration: readDuration)
        } onCancel: {
            Task { await self.abandonIfCancelledRunStalls(runID) }
        }
        let mono = checked.copy
        defer { if let mono { Self.discardConverted(mono.url) } }
        let fileName = tracksCopy == nil ? original(audioURL).lastPathComponent : prepared.lastPathComponent
        // Abort engine work when the caller cancels: a hung engine (e.g. a stalled finalize)
        // would otherwise hold the transcribe slot and block every queued run until relaunch.
        var transcript: Transcript
        let windowEnergies = OSAllocatedUnfairLock<[Double]?>(initialState: nil)
        let reportStage: (@Sendable (TranscribeStage) -> Void)? = stageHandler.map { _ in { @Sendable stage in stageRelay.report(stage) } }
        var handlers = TranscribeHandlers(
            onPartial: partialHandler, onProgress: progressHandler, onStage: reportStage,
            onPreparing: preparingHandler, onWorkProfile: workProfileHandler, onLines: linesHandler
        )
        handlers.onWindowEnergies = { energies in windowEnergies.withLock { $0 = energies } }
        let engineHandlers = handlers
        let engineOptions = options
        func runEngine(on url: URL) async throws -> Transcript {
            try await withTaskCancellationHandler {
                try await activeTranscriber.transcribe(url: url, options: engineOptions, handlers: engineHandlers)
            } onCancel: {
                Task { await self.abandonIfCancelledRunStalls(runID) }
            }
        }
        let decodedFile: URL?
        var rescued: RescuedCopy?
        var skippedAudio = mono?.skipped
        do {
            transcript = try await runEngine(on: mono?.url ?? audioURL)
            decodedFile = nil
        } catch {
            if isCancellation(error) { throw error }
            if readDuration == nil, converted == nil { rescued = try await rescuedCopy(of: audioURL) }
            // Every engine hits this differently (a raw AVAudioFile throw, a wrapped CoreAudio
            // OSStatus, …); the file itself not decoding is the one thing they have in common.
            guard let readDuration = readDuration ?? rescued?.seconds else {
                ParolaLog.error(
                    .models, "transcribe failed on an unreadable file",
                    [.model: .safe(ModelToken(modelName)), .error: .error(error)]
                )
                if let refused = await folderPermission.refusedRead(of: original(audioURL), clock: fileReadClock) { throw refused }
                throw ParolaError.unreadableFile(
                    name: fileName,
                    reason: await Self.unreadableFileReason(at: audioURL, deadline: fileReadDeadline, clock: fileReadClock)
                )
            }
            let decoded: DecodedCopy
            if let rescued {
                decoded = rescued.copy
            } else if mono == nil, let copy = try await decodedCopy(of: audioURL, after: error, duration: readDuration) {
                decoded = copy
            } else {
                throw EngineFailure.wrapping(error, engine: engineID.displayName, step: .transcribing)
            }
            do {
                transcript = try await runEngine(on: decoded.url)
            } catch {
                Self.discardConverted(decoded.url)
                throw EngineFailure.wrapping(error, engine: engineID.displayName, step: .transcribing)
            }
            decodedFile = decoded.url
            skippedAudio = decoded.skipped
        }
        defer { if let decodedFile, decodedFile != handedOver { Self.discardConverted(decodedFile) } }
        let readURL = decodedFile ?? mono?.url ?? audioURL
        let keptURL = decodedFile ?? audioURL
        // An engine can answer a cancel with the chunks that finished, as if the run were complete.
        try Task.checkCancellation()
        // The source asset's own duration, not whatever the engine decoded: engines disagree with
        // each other and Parakeet reports none at all. AVAudioFile can't open every container
        // FluidAudio decodes, so fall back to the AVURLAsset probe (on the same deadline as the
        // readability gate — AVFoundation's own asset queue can wedge exactly like AVAudioFile),
        // then the transcript itself.
        let estimatedDuration: Double? = readDuration == nil && rescued == nil
            ? await AsyncTimeout.run(fileReadDeadline, clock: fileReadClock) {
                await FileAudioSource(url: audioURL).estimatedDuration()
            } ?? nil
            : nil
        let lostByEngine = transcript.skippedAudio
        transcript.durationSeconds = readDuration
            ?? rescued?.seconds
            ?? estimatedDuration
            ?? transcript.segments.map(\.end).max()
        transcript = try await TranscriptFinisher.finish(
            transcript,
            engine: engineID,
            options: options,
            audioURL: readURL,
            windowEnergies: windowEnergies.withLock { $0 },
            readDeadline: fileReadDeadline,
            readClock: fileReadClock
        ) { [options] tidied in
            var labelled = tidied
            if options.diarize {
                try Task.checkCancellation()
                stageRelay.report(.detectingSpeakers)
                labelled = try await self.diarizeUnlessStalled(
                    transcript: tidied,
                    audioURL: readURL,
                    numberOfSpeakers: options.expectedSpeakers,
                    models: speakerModels
                )
            }
            guard let sides = options.speakerSides else { return labelled }
            return await Self.labellingSides(labelled, sides)
        }
        let engineElapsed = engineStartedAt.duration(to: .now)
        transcript.transcriptionSeconds =
            Double(engineElapsed.components.seconds)
            + Double(engineElapsed.components.attoseconds) / 1e18
        transcript.skippedAudio = SkippedAudio.joined(skippedAudio, lostByEngine)
        if transcript.skippedAudio == nil, checked.missingSeconds > 0 {
            transcript.skippedAudio = SkippedAudio(seconds: checked.missingSeconds, places: 1)
        }
        transcript.audioTrack = played?.readsChosen == true ? options.audioTrack : nil
        if readURL != prepared { transcript.sourceURL = prepared }
        if MediaTimecode.mayCarryTimecode(prepared) {
            transcript.mediaTimecode = await AsyncTimeout.run(fileReadDeadline, clock: fileReadClock) {
                await MediaTimecode.start(of: prepared)
            } ?? nil
        }
        if let keepsReadCopy, keptURL != prepared {
            handedOver = keptURL
            keepsReadCopy(keptURL)
        } else if keepsTracksToPlay, converted == nil {
            if let tracksCopy, !tracksCopy.heardByPlayer, keptURL == tracksCopy.url {
                handedOver = keptURL
                await keepAsPlaybackCopy(keptURL, for: prepared)
            } else if let rescued, !rescued.heardByPlayer {
                handedOver = keptURL
                await keepAsPlaybackCopy(keptURL, for: prepared)
            } else {
                await dropKeptCopy(for: prepared)
            }
        }
        ParolaLog.info(
            .models, "transcribe finished",
            [
                .model: .safe(ModelToken(modelName)),
                .engine: .safe(engineID),
                .elapsed: .duration(startedAt.duration(to: .now)),
                .count: .int(transcript.segments.count),
            ]
        )
        return transcript
    }

    /// A link under the extension the file's content calls for, so every reader takes it for what it holds.
    private static func contentNamedLink(to url: URL, extension found: String) -> URL? {
        guard let folder = try? ConvertScratch.make() else { return nil }
        let link = folder.appendingPathComponent(url.lastPathComponent).appendingPathExtension(found)
        do {
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        } catch {
            ConvertScratch.discard(holding: link)
            return nil
        }
        ParolaLog.info(.models, "the file's name doesn't say what it holds; it is read by its content")
        return link
    }

    /// nil for a file the engines open as it is.
    private func openableCopy(of url: URL) async throws -> URL? {
        #if os(macOS)
        guard MediaConversion.needsConversion(url) else { return nil }
        return try await MediaConversion.openableCopy(of: url, ffmpeg: ffmpegPath(), clock: fileReadClock)
        #else
        return nil
        #endif
    }

    struct TracksCopy: Sendable, Equatable {
        let url: URL
        let heardByPlayer: Bool
        let seconds: Double
    }

    struct PlayedTracks: Sendable {
        let copy: TracksCopy?
        /// The run reads the track picked by hand; false when there was none, or the file has no track by that id.
        let readsChosen: Bool
    }

    /// The tracks picked by hand when the file has them, else what a player plays.
    private func playedTracks(of url: URL, chosen: CMPersistentTrackID?) async throws -> PlayedTracks {
        if let whole = try await joinedCopy(of: url) { return PlayedTracks(copy: whole, readsChosen: false) }
        guard let chosen else { return PlayedTracks(copy: try await playedTracksCopy(of: url), readsChosen: false) }
        guard let choice = await AudioTrackChoice.choose(for: url, chosen: chosen, deadline: fileReadDeadline, clock: fileReadClock) else {
            ParolaLog.notice(.models, "the file has no audio track by the id picked; it is read as a player plays it")
            return PlayedTracks(copy: try await playedTracksCopy(of: url), readsChosen: false)
        }
        let copy = try await tracksCopy(of: url, as: choice)
        return PlayedTracks(copy: copy, readsChosen: copy != nil || choice == .asIs)
    }

    /// A copy of MP3 files joined into one that plays past the first; nil for any other file, and when the copy couldn't be made.
    private func joinedCopy(of url: URL) async throws -> TracksCopy? {
        let looked = await BoundedFileRead.run(deadline: fileReadDeadline, clock: fileReadClock) { JoinedMP3.shortHeader(in: url) }
        try Task.checkCancellation()
        guard case .done(let header?) = looked else { return nil }
        let folder = try ConvertScratch.make()
        let base = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent), counted = base.appendingPathExtension("mp3")
        do {
            try await LoudnessPeaks.bounded(deadline: FileReadDeadline.forReading(url), clock: fileReadClock) { stop in
                try JoinedMP3.write(url, without: header, to: counted, stop: stop)
            }
            let tracks = await AudioTrackList.load(from: counted, deadline: fileReadDeadline, clock: fileReadClock).map(\.id)
            let made = try await AudioTrackCopy.make(of: counted, tracks: tracks, to: base, passthrough: false, clock: fileReadClock)
            if let seconds = await copyDuration(made.url) {
                ParolaLog.notice(.models, "a file of several MP3s joined is read past the first", [.audioSeconds: .seconds(seconds)])
                return TracksCopy(url: made.url, heardByPlayer: false, seconds: seconds)
            }
        } catch {
            try Task.checkCancellation()
            ParolaLog.error(.models, "joined MP3 files could not be copied; only the first is read", [.error: .error(error)])
        }
        ConvertScratch.discard(holding: base)
        return nil
    }

    /// The engines decode a file's first audio track; a copy of the tracks a player plays when those differ.
    private func playedTracksCopy(of url: URL) async throws -> TracksCopy? {
        let choice = await AudioTrackChoice.choose(for: url, deadline: fileReadDeadline, clock: fileReadClock, isSilent: trackSilence)
        return try await tracksCopy(of: url, as: choice)
    }

    private func tracksCopy(of url: URL, as choice: AudioTrackChoice) async throws -> TracksCopy? {
        try Task.checkCancellation()
        switch choice {
        case .asIs:
            return nil
        case .noAudioTrack:
            ParolaLog.notice(.models, "the file has no audio track")
            throw ParolaError.unreadableFile(name: url.lastPathComponent, reason: FixedFailureText.fileHasNoAudioTrack)
        case .tracks(let tracks, let heardByPlayer):
            let clock = fileReadClock
            let copier = trackCopier ?? { url, tracks, base, passthrough in
                try await AudioTrackCopy.make(of: url, tracks: tracks, to: base, passthrough: passthrough, clock: clock)
            }
            var base: URL?
            do {
                let folder = try ConvertScratch.make()
                let named = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent)
                base = named
                for passthrough in [true, false] {
                    let made = try await copier(url, tracks, named, passthrough)
                    if let seconds = await copyDuration(made.url) {
                        ParolaLog.info(.models, "read the tracks a player plays from a copy", [.count: .int(tracks.count), .mode: .safe(made.mode)])
                        return TracksCopy(url: made.url, heardByPlayer: heardByPlayer, seconds: seconds)
                    }
                    ParolaLog.notice(.models, "a copy of the tracks a player plays would not open", [.mode: .safe(made.mode)])
                    try? FileManager.default.removeItem(at: made.url)
                    if made.mode != .passthrough { break }
                }
                ConvertScratch.discard(holding: named)
                return nil
            } catch {
                if let base { ConvertScratch.discard(holding: base) }
                try Task.checkCancellation()
                ParolaLog.notice(.models, "the tracks a player plays could not be copied; the file is read as it is", [.error: .error(error)])
                return nil
            }
        }
    }

    /// The copy's own length, which also proves it opens: the track that was read, not the file's first.
    private func copyDuration(_ copy: URL) async -> Double? {
        let read = await BoundedFileRead.run(deadline: fileReadDeadline, clock: fileReadClock) { [readabilityProbe] in readabilityProbe(copy) }
        guard case .done(let seconds) = read else { return nil }
        return seconds
    }

    private var keptCopiesHome: URL {
        #if os(macOS)
        keptCopiesFolder ?? PlaybackCopies.defaultTemporaryFolder
        #else
        keptCopiesFolder ?? FileManager.default.temporaryDirectory
        #endif
    }

    /// The track a run fell back to is what the entry plays from then on, so opening it never decides again.
    private func keepAsPlaybackCopy(_ copy: URL, for media: URL) async {
        #if os(macOS)
        await sweepKeptCopiesOnce()
        let home = keptCopiesHome
        let kept = await BoundedFileRead.run(deadline: FileReadDeadline.forReading(copy), clock: fileReadClock) {
            PlaybackCopy.keep(copy, for: media, temporaryFolder: home)
        }
        if case .timedOut = kept { ParolaLog.notice(.models, "a copy to play took too long to keep") }
        #else
        Self.discardConverted(copy)
        #endif
    }

    /// A run that read the player's own pick leaves no copy of an earlier fallback to be played or adopted.
    private func dropKeptCopy(for media: URL) async {
        #if os(macOS)
        await sweepKeptCopiesOnce()
        let home = keptCopiesHome
        _ = await BoundedFileRead.run(deadline: FileReadDeadline.header, clock: fileReadClock) {
            PlaybackCopy.dropStaleTrackCopy(for: media, temporaryFolder: home)
        }
        #endif
    }

    private func sweepKeptCopiesOnce() async {
        #if os(macOS)
        guard !sweptKeptCopies else { return }
        sweptKeptCopies = true
        let home = keptCopiesHome
        _ = await BoundedFileRead.run(deadline: FileReadDeadline.header, clock: fileReadClock) {
            PlaybackCopy.sweep(home, olderThan: PlaybackCopy.keptCopyLifetime, now: Date())
        }
        #endif
    }

    /// A folder for kept copies also turns keeping on, as the app does.
    func useTrackProbes(silence: AudioTrackChoice.SilenceProbe? = nil, copier: AudioTrackCopy.Maker? = nil, keptCopiesIn folder: URL? = nil) {
        trackSilence = silence
        trackCopier = copier
        keptCopiesFolder = folder
        if folder != nil { keepsTracksToPlay = true }
    }

    private static func discardConverted(_ url: URL) {
        ConvertScratch.discard(holding: url)
    }

    struct DecodedCopy: Sendable {
        let url: URL
        /// What the copy holds as silence in place of audio that would not decode; nil when ffmpeg decoded all of it.
        let skipped: SkippedAudio?
    }

    /// A copy every engine reads when macOS opens the file and then stops decoding it partway; nil when that isn't what failed.
    /// ffmpeg decodes what macOS refuses; without it, or when it fails too, the parts macOS refuses are read as silence.
    private func decodedCopy(of url: URL, after error: any Error, duration: Double) async throws -> DecodedCopy? {
        guard Self.mayBeDecodeFailure(error) else { return nil }
        let check = await BoundedFileRead.run(
            deadline: FileReadDeadline.forDecoding(url, durationSeconds: duration), clock: fileReadClock
        ) { DecodeCheck.stopsPartway(url) }
        guard case .done(true) = check else { return nil }
        ParolaLog.notice(.models, "macOS stopped decoding a file partway", [.error: .error(error)])
        #if os(macOS)
        do {
            let whole = try await MediaConversion.decodedCopy(of: url, ffmpeg: ffmpegPath(), clock: fileReadClock)
            let missing = duration - (await copyDuration(whole) ?? duration)
            guard missing > LostAudio.lengthSlack else { return DecodedCopy(url: whole, skipped: nil) }
            // ffmpeg leaves out what it can't decode, and every line after it would come too early.
            guard let read = try await copyReadingPastDamage(of: url, duration: duration) else {
                return DecodedCopy(url: whole, skipped: SkippedAudio(seconds: missing, places: 1))
            }
            Self.discardConverted(whole)
            return read
        } catch let failure as ParolaError {
            guard case .unreadableFile = failure else { throw failure }
            if let read = try await copyReadingPastDamage(of: url, duration: duration) { return read }
            throw failure
        }
        #else
        if let read = try await copyReadingPastDamage(of: url, duration: duration) { return read }
        throw ParolaError.unreadableFile(name: url.lastPathComponent, reason: FixedFailureText.audioPartlyUndecodable)
        #endif
    }

    /// A mono copy for an engine that would drop a channel or hear a distorted file, and how much sound the file's length promises that isn't in it.
    private func checkedSound(of url: URL, engineID: EngineID, duration: Double?) async throws -> (copy: DecodedCopy?, missingSeconds: Double) {
        guard let duration, engineID != .cloud else { return (nil, 0) }
        let hearsOneChannel = engineID == .appleSpeech
        let looked = await BoundedFileRead.run(
            deadline: FileReadDeadline.forDecoding(url, durationSeconds: duration), clock: fileReadClock
        ) { SoundCheck.look(at: url, hearsOneChannel: hearsOneChannel) }
        try Task.checkCancellation()
        guard case .done(let found) = looked else { return (nil, 0) }
        guard let mix = found.mix else { return (nil, found.missingSeconds) }
        let bytes = Int64(duration * DamagedAudioCopy.rate) * Int64(MemoryLayout<Int16>.size) + Int64(HelperAudio.spareDiskBytes)
        if let space = DiskSpace.reading(FileManager.default.temporaryDirectory), space.freeBytes < bytes {
            throw ParolaError.ioError(FixedFailureText.audioCopyNotWritten)
        }
        guard let copy = try await copyReadingPastDamage(of: url, duration: duration, mix: mix) else { return (nil, found.missingSeconds) }
        #if os(macOS)
        // A packet Apple's decoder refuses may be one ffmpeg reads.
        if copy.skipped != nil, found.missingSeconds == 0,
           let whole = try? await MediaConversion.decodedCopy(of: url, ffmpeg: ffmpegPath(), clock: fileReadClock) {
            if let seconds = await copyDuration(whole), duration - seconds <= LostAudio.lengthSlack {
                Self.discardConverted(copy.url)
                return (DecodedCopy(url: whole, skipped: nil), 0)
            }
            Self.discardConverted(whole)
        }
        try Task.checkCancellation()
        #endif
        return (copy, found.missingSeconds)
    }

    struct RescuedCopy: Sendable {
        let copy: DecodedCopy
        let seconds: Double
        /// False when the player can't open the file either and has to play this copy.
        let heardByPlayer: Bool
    }

    /// A copy of a file no engine opens: a recording whose length was never written, sound that only AVFoundation's asset reader
    /// takes, as in a transport stream, or on the Mac anything ffmpeg reads. nil for a file that isn't media.
    private func rescuedCopy(of url: URL) async throws -> RescuedCopy? {
        let kind = await BoundedFileRead.run(deadline: fileReadDeadline, clock: fileReadClock) { MediaSniff.fileExtension(ofContentsOf: url) }
        try Task.checkCancellation()
        guard case .done(let kind?) = kind else { return nil }
        let folder = try ConvertScratch.make()
        let base = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent)
        var openable = url
        if kind == "wav" {
            let repaired = base.appendingPathExtension("wav")
            let made = await BoundedFileRead.run(deadline: FileReadDeadline.forReading(url), clock: fileReadClock) {
                (try? FileManager.default.copyItem(at: url, to: repaired)) != nil && WAVHeaderRepair.makeReadable(repaired)
            }
            if case .done(true) = made { openable = repaired }
        }
        let promised = await AsyncTimeout.run(fileReadDeadline, clock: fileReadClock) { [openable] in
            await FileAudioSource(url: openable).estimatedDuration()
        } ?? nil
        func rescued(_ copy: URL, heardByPlayer: Bool) async -> RescuedCopy? {
            guard let seconds = await copyDuration(copy) else { return nil }
            let missing = (promised ?? seconds) - seconds
            let skipped = missing > LostAudio.lengthSlack ? SkippedAudio(seconds: missing, places: 1) : nil
            ParolaLog.notice(.models, "a file no engine opens was read from a copy", [.audioSeconds: .seconds(seconds)])
            return RescuedCopy(copy: DecodedCopy(url: copy, skipped: skipped), seconds: seconds, heardByPlayer: heardByPlayer)
        }
        let tracks = await AudioTrackList.load(from: openable, deadline: fileReadDeadline, clock: fileReadClock).map(\.id)
        if let first = tracks.first,
           let made = try? await AudioTrackCopy.make(of: openable, tracks: [first], to: base, passthrough: false, clock: fileReadClock),
           let copy = await rescued(made.url, heardByPlayer: openable == url) { return copy }
        try Task.checkCancellation()
        ConvertScratch.discard(holding: base)
        #if os(macOS)
        if let ffmpeg = ffmpegPath(), let made = try? await MediaConversion.openableCopy(of: url, ffmpeg: ffmpeg, clock: fileReadClock) {
            if let copy = await rescued(made, heardByPlayer: false) { return copy }
            Self.discardConverted(made)
        }
        try Task.checkCancellation()
        #endif
        return nil
    }

    /// nil when no part of the file decodes, or the read ran out of time.
    private func copyReadingPastDamage(of url: URL, duration: Double, mix: SoundCheck.Mix? = nil) async throws -> DecodedCopy? {
        let folder = try ConvertScratch.make()
        let output = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".wav")
        do {
            let made = try await LoudnessPeaks.bounded(
                deadline: FileReadDeadline.forDecoding(url, durationSeconds: duration), clock: fileReadClock
            ) { stop in try DamagedAudioCopy.make(of: url, to: output, mix: mix, stop: stop) }
            guard let made else {
                ConvertScratch.discard(holding: output)
                return nil
            }
            guard made.skipped.seconds > 0 else { return DecodedCopy(url: made.url, skipped: nil) }
            ParolaLog.notice(.models, "read a file past the audio macOS would not decode", [
                .audioSeconds: .seconds(made.skipped.seconds), .count: .int(made.skipped.places),
            ])
            return DecodedCopy(url: made.url, skipped: made.skipped)
        } catch {
            ConvertScratch.discard(holding: output)
            try Task.checkCancellation()
            ParolaLog.notice(.models, "a file could not be read past its damaged audio", [.error: .error(error)])
            // Read as it is, the file would lose a channel without a word.
            if mix != nil { throw ParolaError.ioError(FixedFailureText.audioCopyNotWritten) }
            return nil
        }
    }

    /// WhisperKit and the diarizer wrap a failed read in `audioLoadFailed`, Parakeet in `engineFailed`, Apple Speech not at all.
    static func mayBeDecodeFailure(_ error: any Error) -> Bool {
        if error is CloudTranscriptionError || error is EngineHelperError { return false }
        guard let parola = error as? ParolaError else { return true }
        switch parola {
        case .audioLoadFailed, .transcriptionFailed: return true
        case .engineFailed(let failure): return !failure.stopsEveryFile
        default: return false
        }
    }

    /// After the diarizer and before sentences join, so no join carries one side's words into the other's segment.
    static func labellingSides(_ transcript: Transcript, _ sides: SpeakerSides) async -> Transcript {
        let segments = transcript.segments
        let read = await BoundedFileRead.run(deadline: FileReadDeadline.forReading(sides.stereo)) {
            Result { try SpeakerSideAttribution.label(segments: segments, stereo: sides.stereo, meLabel: sides.meLabel) }
        }
        guard case .done(.success(let labelled)) = read else {
            ParolaLog.notice(.models, "a meeting's two sides could not be read; its segments keep their speakers")
            return transcript
        }
        var sided = transcript
        sided.segments = labelled
        return sided
    }

    /// Brings the speaker models down through `fetch`, which can show the download; with `ahead`, from the start of a run that will
    /// need them rather than at its end.
    public func useSpeakerModelFetch(ahead: Bool, _ fetch: @escaping SpeakerModelFetch) async {
        await diarizer.useFetch(ahead: ahead, fetch)
    }

    /// Hears how far the speaker models are when a run has to download them, from 0 to 1.
    public func reportSpeakerModelDownload(to report: @escaping @Sendable (Double) -> Void) async {
        await diarizer.reportDownload(to: report)
    }

    /// Stages speaker labels in place of SpeakerKit. Internal, so the CLI and both apps always
    /// run the real diarizer.
    func useDiarization(_ step: @escaping DiarizeStep) {
        diarizeStep = step
    }

    func useSpeakerDeadline(quietFor limit: Duration, clock: any Clock<Duration>) {
        speakerQuietLimit = limit
        speakerClock = clock
    }

    /// Stands in for the header read that proves a file opens. Internal, like `useDiarization`.
    func useReadabilityProbe(_ probe: @escaping ReadabilityProbe) {
        readabilityProbe = probe
    }

    func useCloudTransport(_ transport: any CloudHTTPTransport, clock: any Clock<Duration>) {
        cloudTransport = transport
        cloudClock = clock
    }

    func useFolderPermission(_ permission: FolderPermission) {
        folderPermission = permission
    }

    var queuedRunCount: Int { transcribeWaiters.count }

    /// Labels an existing transcript's speakers again from its audio. The text stays; a line two people share is cut where the voice changes.
    /// A meeting's `speakerSides` label your side again, as its first run did.
    public func relabelSpeakers(
        transcript: Transcript, audioURL: URL, numberOfSpeakers: Int?, speakerSides: SpeakerSides? = nil
    ) async throws -> Transcript {
        let ownsIdle = activeRun == nil
        if ownsIdle { cancelIdleTimer() }
        defer { if ownsIdle, activeRun == nil { scheduleIdleUnload() } }
        var bare = transcript
        bare.segments = transcript.segments.map { segment in
            var bare = segment
            bare.speaker = nil
            // Words an edit left behind would put the old text back.
            if let words = segment.words, !SegmentSurgery.holds(words, in: segment.text) { bare.words = nil }
            return bare
        }
        let heard = try await heardAudio(of: audioURL)
        defer { if let made = heard.made { Self.discardConverted(made) } }
        var labelled: Transcript
        do {
            labelled = try await diarize(transcript: bare, audioURL: heard.url, numberOfSpeakers: numberOfSpeakers)
        } catch {
            guard !isCancellation(error), let duration = transcript.durationSeconds,
                  let copy = try await decodedCopy(of: heard.url, after: error, duration: duration)
            else { throw error }
            defer { Self.discardConverted(copy.url) }
            labelled = try await diarize(transcript: bare, audioURL: copy.url, numberOfSpeakers: numberOfSpeakers)
        }
        if let speakerSides { labelled = await Self.labellingSides(labelled, speakerSides) }
        return transcript.takingSpeakers(from: labelled)
    }

    /// What a run reads of a file: the copy it kept when it fell back to another track, else the tracks a player plays.
    private func heardAudio(of url: URL) async throws -> (url: URL, made: URL?) {
        #if os(macOS)
        if let kept = PlaybackCopy.keptCopy(for: url, temporaryFolder: keptCopiesFolder ?? PlaybackCopies.defaultTemporaryFolder) {
            return (kept, nil)
        }
        #endif
        guard let copy = try await playedTracksCopy(of: url) else { return (url, nil) }
        return (copy.url, copy.url)
    }

    private func diarize(
        transcript: Transcript,
        audioURL: URL,
        numberOfSpeakers: Int?,
        models: Task<Void, any Error>? = nil,
        onActivity: @escaping @Sendable () -> Void = {}
    ) async throws -> Transcript {
        if let diarizeStep {
            return try await diarizeStep(transcript, audioURL, numberOfSpeakers)
        }
        return try await diarizer.diarize(
            transcript: transcript,
            audioURL: audioURL,
            numberOfSpeakers: numberOfSpeakers,
            models: models,
            onActivity: onActivity
        )
    }

    /// A diarizer that stops moving on, or throws, leaves the transcript as it is, marked, rather than holding the run at its last percent.
    private func diarizeUnlessStalled(
        transcript: Transcript,
        audioURL: URL,
        numberOfSpeakers: Int?,
        models: Task<Void, any Error>?
    ) async throws -> Transcript {
        let labelled: Transcript?
        do {
            labelled = try await StallDeadline.run(quietFor: speakerQuietLimit, clock: speakerClock) { beat in
                try await self.diarize(
                    transcript: transcript, audioURL: audioURL, numberOfSpeakers: numberOfSpeakers, models: models, onActivity: beat
                )
            }
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            ParolaLog.notice(.models, "speaker detection failed; the transcript keeps no speakers")
            var unlabelled = transcript
            unlabelled.speakersSkipped = .failed
            return unlabelled
        }
        if let labelled { return labelled }
        ParolaLog.notice(
            .models, "speaker detection stalled; the transcript keeps no speakers",
            [.elapsed: .duration(speakerQuietLimit)]
        )
        var unlabelled = transcript
        unlabelled.speakersSkipped = .tookTooLong
        return unlabelled
    }

    private func acquireTranscribeSlot() async throws -> Int {
        while activeRun != nil {
            try Task.checkCancellation()
            // On cancel, wake every waiter: the cancelled one re-loops into the check above
            // and throws; the rest re-queue.
            await withTaskCancellationHandler {
                await withCheckedContinuation { transcribeWaiters.append($0) }
            } onCancel: {
                Task { await self.wakeTranscribeWaiters() }
            }
        }
        return claimTranscribeSlot()
    }

    private func tryAcquireTranscribeSlot() -> Int? {
        guard activeRun == nil, transcribeWaiters.isEmpty else { return nil }
        return claimTranscribeSlot()
    }

    private func claimTranscribeSlot() -> Int {
        lastRunID &+= 1
        activeRun = lastRunID
        return lastRunID
    }

    private func releaseTranscribeSlot(_ runID: Int) {
        guard activeRun == runID else { return }
        activeRun = nil
        if unloadWhenRunEnds, transcribeWaiters.isEmpty {
            unloadWhenRunEnds = false
            cancelIdleTimer()
            let unloadRun = claimTranscribeSlot()
            Task { await self.unloadModel(holding: unloadRun) }
        }
        wakeTranscribeWaiters()
    }

    /// A cancelled run still inside the engine after the grace loses its slot and transcriber, so a parked read can't block every later run until relaunch.
    private func abandonIfCancelledRunStalls(_ runID: Int) async {
        // Only this run's own engine: a cancel delivered as the body completes must not reach into
        // whichever run has taken the slot since.
        guard activeRun == runID else { return }
        await cancelInFlight()
        try? await Task.sleep(for: abandonGrace)
        guard activeRun == runID else { return }
        // The zombie's engine keeps its weights resident until its parked read finally returns —
        // unload() would itself block, so the next run just loads a second copy.
        let zombieModel = await transcriber?.loadedModelName() ?? "unknown"
        guard activeRun == runID else { return }
        transcriber = nil
        transcriberEngineID = nil
        releaseTranscribeSlot(runID)
        ParolaLog.notice(
            .models, "abandoned a cancelled run that never unwound",
            [.model: .safe(ModelToken(zombieModel))]
        )
    }

    private func wakeTranscribeWaiters() {
        let waiters = transcribeWaiters
        transcribeWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Best-effort warm-up: bootstraps the engine and loads the requested model if it's installed.
    /// No-ops if the model isn't downloaded, a run is active or queued, load fails, or a zero idle timeout would unload it at once.
    public func prewarm(modelName: String) async {
        guard idleTimeout > 0 else { return }
        installPressureSourceIfNeeded()
        await ensureBootstrap()
        // Holds the transcribe slot: an overlapping prewarm would re-arm the idle timers
        // mid-run and swap the active transcriber out from under the run.
        guard modelStore.isInstalled(modelName), let runID = tryAcquireTranscribeSlot() else { return }
        defer { releaseTranscribeSlot(runID) }
        let engineID = ModelCatalog.variant(id: modelName)?.engineID ?? .whisperKit
        do {
            cancelIdleTimer()
            defer { scheduleIdleUnload() }
            let mock = await registry.mock(for: engineID)
            let active = try await ensureTranscriber(for: engineID, mock: mock)
            try await load(modelName, on: active, isMock: mock != nil)
        } catch {
            ParolaLog.debug(
                .models, "prewarm failed for \(ModelToken(modelName))", [.error: .error(error)]
            )
        }
    }

    /// The one place a model loads for a run, so the app, the CLI and MCP all clear the copies it replaced once it works.
    private func load(_ modelName: String, on active: any Transcriber, isMock: Bool) async throws {
        do {
            try await active.load(model: modelName)
        } catch {
            let engine = ModelCatalog.variant(id: modelName)?.engineID ?? .whisperKit
            throw EngineFailure.wrapping(error, engine: engine.displayName, step: .loading, model: modelName)
        }
        if !isMock { modelStore.noteUse(of: modelName) }
        guard !isMock,
              ModelCatalog.variant(id: modelName)?.downloadSource.supersededInstallDirectories.isEmpty == false,
              modelsWithEarlierCopiesHandled.insert(modelName).inserted
        else { return }
        let store = modelStore
        var inUse = [store.installedURL(for: modelName)]
        if let loaded = await active.loadedModelName() { inUse.append(store.installedURL(for: loaded)) }
        let previous = earlierCopiesCleanup
        earlierCopiesCleanup = Task.detached(priority: .utility) {
            await previous?.value
            store.reclaimSupersededCopies(of: modelName, keeping: inUse)
        }
    }

    func finishEarlierCopiesCleanup() async {
        await earlierCopiesCleanup?.value
    }

    /// Unloads `name` if it is the loaded model and no run is active or queued.
    public func unloadModel(ifLoaded name: String) async {
        guard let slot = tryAcquireTranscribeSlot() else { return }
        defer { releaseTranscribeSlot(slot) }
        guard await transcriber?.loadedModelName() == name else { return }
        await unloadModel()
    }

    /// A run in flight keeps its model: unloading under it frees nothing and breaks what it still reads.
    func unloadUnderPressure() async {
        guard let slot = tryAcquireTranscribeSlot() else {
            unloadWhenRunEnds = true
            return
        }
        await unloadModel(holding: slot)
    }

    private func unloadModel(holding slot: Int) async {
        await unloadModel()
        releaseTranscribeSlot(slot)
    }

    public func unloadModel() async {
        cancelIdleTimer()
        unloadWhenRunEnds = false
        if let transcriber {
            await transcriber.unload()
        }
        transcriber = nil
        transcriberEngineID = nil
        await diarizer.unload()
    }

    /// Signals the currently loaded transcriber to abort any in-flight work.
    public func cancelInFlight() async {
        await transcriber?.cancelInFlight()
    }

    public func currentModel() async -> String? {
        await transcriber?.loadedModelName()
    }

    /// Drops a prompt or word timings the engine can't produce instead of failing the run.
    static func supportedOptions(
        _ options: TranscriptionOptions,
        capabilities: EngineCapabilities,
        engineID: EngineID
    ) -> TranscriptionOptions {
        var options = options
        if options.initialPrompt != nil, !capabilities.supportsInitialPrompt {
            ParolaLog.notice(.models, "engine \(engineID) takes no prompt; dropped it")
            options.initialPrompt = nil
        }
        if options.wordTimestamps, !capabilities.supportsWordTimestamps {
            ParolaLog.notice(.models, "engine \(engineID) emits no word timings; dropped the request")
            options.wordTimestamps = false
        }
        return options
    }

    private func validate(
        options: TranscriptionOptions,
        engineID: EngineID,
        variant: ModelVariant?
    ) async throws -> EngineCapabilities {
        if engineID == .cloud, managedConfiguration.policyForbidsCloudTranscription {
            ParolaLog.notice(.models, "rejected by policy: online transcription")
            throw ParolaError.policyRestricted(FixedFailureText.cloudTranscriptionDisabled)
        }
        if let allowed = managedConfiguration.allowedEngines, !allowed.contains(engineID) {
            ParolaLog.notice(.models, "rejected by policy: engine \(engineID)")
            throw ParolaError.policyRestricted(
                FixedFailureText.engineDisabled(engineID.displayName)
            )
        }
        if managedConfiguration.requireEnglishOnly,
           let language = options.language, language.lowercased() != "en" {
            ParolaLog.notice(.models, "rejected by policy: language")
            throw ParolaError.policyRestricted(
                FixedFailureText.englishOnly
            )
        }
        let registered = engineID == .cloud ? CloudTranscriber.capabilities : await registry.capabilities(for: engineID)
        guard let baseCaps = registered else {
            ParolaLog.error(.models, "engine \(engineID) is not registered")
            throw ParolaError.engineNotRegistered(engineID.rawValue)
        }
        let caps = baseCaps.tightened(by: variant?.languageScope)
        if let language = options.language, !caps.supportedLanguages.allows(language) {
            ParolaLog.notice(
                .models, "engine \(engineID) rejected language",
                [.language: .safe(LanguageToken(language))]
            )
            let store = modelStore
            throw ParolaError.languageNotKnown(Self.languageRejection(
                language, engineID: engineID, variant: variant, supported: caps.supportedLanguages,
                isInstalled: { store.isInstalled($0) }
            ))
        }
        if options.task == .translate, !caps.supportsTranslate {
            ParolaLog.notice(.models, "engine \(engineID) rejected translate")
            throw ParolaError.unsupportedForEngine(FixedFailureText.cannotTranslate(engineID.displayName))
        }
        if options.diarize, !caps.supportsDiarization {
            ParolaLog.notice(.models, "engine \(engineID) rejected diarize")
            throw ParolaError.unsupportedForEngine(FixedFailureText.cannotLabelSpeakers(engineID.displayName))
        }
        return caps
    }

    /// The causes worth naming without reading the file's bytes — everything else stays silent rather than guess.
    static func unreadableFileReason(
        at url: URL,
        deadline: Duration = FileReadDeadline.header,
        clock: any Clock<Duration> = ContinuousClock()
    ) async -> String? {
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64, size == 0 {
            return FixedFailureText.fileIsEmpty
        }
        #if os(macOS)
        if FileManager.default.fileExists(atPath: url.path), !FileManager.default.isReadableFile(atPath: url.path) {
            return FixedFailureText.fileNotPermitted
        }
        #endif
        let isProtected = await AsyncTimeout.run(deadline, clock: clock) {
            (try? await AVURLAsset(url: url).load(.hasProtectedContent)) == true
        }
        if isProtected == true { return FixedFailureText.fileIsCopyProtected }
        if !MediaFileKind.isOpenableByMacOS(name: url.lastPathComponent) { return FixedFailureText.fileTypeNotReadable }
        return FixedFailureText.audioNotReadable
    }

    /// Names the model rather than the engine: the usual cause is an English-only variant on an
    /// otherwise multilingual engine, and blaming the engine sends people looking in the wrong place.
    private static func languageRejection(
        _ language: String,
        engineID: EngineID,
        variant: ModelVariant?,
        supported: SupportedLanguages,
        isInstalled: (String) -> Bool
    ) -> LanguageRejection {
        guard let variant else { return LanguageRejection(model: engineID.displayName, language: language) }
        let known: [String] = if case .only(let codes) = supported { Array(codes) } else { [] }
        return LanguageRejection(
            model: variant.id, language: language, known: known,
            alternative: ModelCatalog.variantSupporting(language: language, preferring: engineID, isInstalled: isInstalled)?.id
        )
    }

    private func ensureBootstrap() async {
        let registered = await registry.registeredEngines()
        if registered.isEmpty {
            await ParolaCoreBootstrap.registerBuiltInEngines(registry: registry)
        }
    }

    private func ensureTranscriber(
        for engineID: EngineID,
        mock: MockTranscriberResponse?
    ) async throws -> any Transcriber {
        if let existing = transcriber, transcriberEngineID == engineID, transcriberIsMock == (mock != nil) {
            return existing
        }
        if let old = transcriber {
            await old.unload()
        }
        let fresh = engineID == .cloud && mock == nil
            ? CloudTranscriber(transport: cloudTransport, clock: cloudClock)
            : try await registry.transcriber(for: engineID, store: modelStore, mock: mock)
        transcriber = fresh
        transcriberEngineID = engineID
        transcriberIsMock = mock != nil
        return fresh
    }

    private func defaultModelName(for options: TranscriptionOptions) -> String {
        ModelCatalog.defaultModelID(for: options, configuration: managedConfiguration)
    }

    /// The model a `transcribe` with these options would run, and whether it has to be fetched first.
    public func modelPlan(for options: TranscriptionOptions) async -> (model: String, needsDownload: Bool) {
        if let cloud = options.cloud { return (cloud.service.model, false) }
        let model = options.model ?? defaultModelName(for: options)
        guard !modelStore.isInstalled(model) else { return (model, false) }
        let engineID = ModelCatalog.variant(id: model)?.engineID ?? .whisperKit
        return (model, await registry.mock(for: engineID) == nil)
    }

    /// How long the loaded model waits after its last use before it unloads; an idle model starts the new wait now.
    public func setIdleTimeout(_ seconds: TimeInterval) {
        idleTimeout = seconds
        guard activeRun == nil, transcribeWaiters.isEmpty, transcriber != nil else { return }
        scheduleIdleUnload()
    }

    private func scheduleIdleUnload() {
        diarizerIdle.arm(after: .seconds(min(diarizerIdleTimeout, idleTimeout)), clock: clock) { [weak self] epoch in
            await self?.unloadDiarizerIfIdle(epoch: epoch)
        }
        modelIdle.arm(after: idleTimeout.isFinite ? .seconds(idleTimeout) : nil, clock: clock) { [weak self] epoch in
            await self?.unloadIfIdle(epoch: epoch)
        }
    }

    /// Queues for the slot like a run, so it never unloads under whoever holds it; a holder that re-armed the timers makes it stale.
    private func unloadDiarizerIfIdle(epoch: Int) async {
        guard diarizerIdle.isCurrent(epoch), let slot = try? await acquireTranscribeSlot() else { return }
        defer { releaseTranscribeSlot(slot) }
        guard diarizerIdle.isCurrent(epoch) else { return }
        await diarizer.unload()
    }

    private func unloadIfIdle(epoch: Int) async {
        guard modelIdle.isCurrent(epoch), let slot = try? await acquireTranscribeSlot() else { return }
        defer { releaseTranscribeSlot(slot) }
        guard modelIdle.isCurrent(epoch) else { return }
        await unloadModel()
        ParolaLog.info(.models, "model unloaded after idle", [.elapsed: .seconds(idleTimeout)])
    }

    private func cancelIdleTimer() {
        modelIdle.disarm()
        diarizerIdle.disarm()
    }

    private func installPressureSourceIfNeeded() {
        guard observesMemoryPressure, pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global())
        source.setEventHandler { [weak self] in
            guard let self else { return }
            Task { await self.unloadUnderPressure() }
        }
        source.activate()
        pressureSource = source
    }
}

/// The session names the preparing stage before it converts a file, and the engine names it again before it decodes: a stage is passed on once.
private final class StageRelay: Sendable {
    private let handler: (@Sendable (TranscribeStage) -> Void)?
    private let last = OSAllocatedUnfairLock<TranscribeStage?>(initialState: nil)

    init(_ handler: (@Sendable (TranscribeStage) -> Void)?) {
        self.handler = handler
    }

    func report(_ stage: TranscribeStage) {
        let isNew = last.withLock { last in
            defer { last = stage }
            return last != stage
        }
        if isNew { handler?(stage) }
    }
}
