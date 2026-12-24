import AVFoundation
import Foundation
@preconcurrency import WhisperKit
import os

/// Thin async wrapper over WhisperKit. Owns one WhisperKit instance at a time.
actor WhisperKitTranscriber: Transcriber {
    static let engineID = EngineID.whisperKit
    static let capabilities = EngineCapabilities.whisperKitDefaults

    private var whisperKit: WhisperKit?
    private var loadedModel: String?
    private let modelStore: ModelStore
    private let signposter = OSSignposter(subsystem: "app.parola.core", category: "engine.whisperkit")

    init(modelStore: ModelStore) {
        self.modelStore = modelStore
    }

    func load(model: String) async throws {
        if loadedModel == model, whisperKit != nil { return }
        let interval = signposter.beginInterval("load", "model=\(model, privacy: .public)")
        defer { signposter.endInterval("load", interval) }
        let startedAt = ContinuousClock.now
        // A switch lets the old model go first, so the two are never resident together.
        whisperKit = nil
        loadedModel = nil
        let ownTokenizer = try await Self.offlineTokenizerFolder(for: model, in: modelStore)
        do {
            let folder = modelStore.installedURL(for: model).path
            let kit = try await LanguageHearingKit(
                model: model,
                downloadBase: modelStore.directory,
                modelFolder: folder,
                tokenizerFolder: ownTokenizer,
                computeOptions: StreamingModelCache.liveComputeOptions,
                verbose: false,
                logLevel: .none,
                prewarm: false,
                load: true,
                download: false
            )
            self.whisperKit = kit
            self.loadedModel = model
            ParolaLog.info(
                .engineWhisperKit, "model \(ModelToken(model)) loaded",
                [.elapsed: .duration(startedAt.duration(to: .now))]
            )
        } catch {
            ParolaLog.error(
                .engineWhisperKit, "model \(ModelToken(model)) failed to load",
                [.error: .error(error)]
            )
            throw Self.loadFailure(error, model: model)
        }
    }

    /// Whisper's files are the usual reason a load fails, whatever its library says, unless memory ran out.
    static func loadFailure(_ error: any Error, model: String) -> any Error {
        if isCancellation(error) { return CancellationError() }
        if EngineFailure.cause(of: error, step: .loading) == .outOfMemory {
            return EngineFailure.wrapping(error, engine: "Whisper", step: .loading)
        }
        return ParolaError.modelLoadFailed(model, underlying: error.localizedDescription)
    }

    /// An added model's tokenizer folder, tried here first because WhisperKit fetches one it can't load; nil for other models.
    static func offlineTokenizerFolder(for model: String, in store: ModelStore) async throws -> URL? {
        guard let folder = try store.addedModelReadyToLoad(model) else { return nil }
        for candidate in AddedModelCheck.tokenizerFoldersWhisperKitReads(in: folder) {
            do {
                _ = try await AutoTokenizerWrapper.from(modelFolder: candidate, hubApi: HubApiWrapper(downloadBase: candidate))
            } catch {
                ParolaLog.error(.engineWhisperKit, "an added model's tokenizer didn't load", [.error: .error(error)])
                throw AddedModelProblem.unreadableTokenizer("tokenizer.json")
            }
        }
        return folder
    }

    func unload() {
        let interval = signposter.beginInterval("unload")
        defer { signposter.endInterval("unload", interval) }
        whisperKit = nil
        loadedModel = nil
    }

    func loadedModelName() -> String? { loadedModel }

    static func download(
        variant: String,
        downloadBase: URL,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> URL {
        do {
            try RealDownloads.requireAllowed(for: variant, over: nil)
            return try await WhisperKit.download(
                variant: variant,
                downloadBase: downloadBase,
                useBackgroundSession: false,
                progressCallback: { p in progress?(p.fractionCompleted) }
            )
        } catch {
            if isCancellation(error) { throw CancellationError() }
            ParolaLog.error(
                .models, "whisperkit download failed for \(ModelToken(variant))",
                [.error: .error(error)]
            )
            throw ModelDownloadFailure.wrapping(error, model: variant)
        }
    }

    func transcribe(
        url: URL,
        options: TranscriptionOptions,
        handlers: TranscribeHandlers
    ) async throws -> Transcript {
        guard let kit = whisperKit, let modelName = loadedModel else {
            ParolaLog.fault(.engineWhisperKit, "transcribe called with no model loaded")
            throw ParolaError.engineLoadFailed(FixedFailureText.engineModelNotLoaded)
        }
        let interval = signposter.beginInterval("transcribe", "model=\(modelName, privacy: .public)")
        defer { signposter.endInterval("transcribe", interval) }
        handlers.onStage?(.preparingAudio)
        let header = await BoundedFileRead.run(deadline: FileReadDeadline.header) { FileAudioSource(url: url).synchronousDuration() }
        let duration: Double? = if case .done(let seconds) = header { seconds } else { nil }
        let preparing = handlers.onPreparing
        preparing?(0)
        let loadShare = Self.loadShare
        let loading: (@Sendable (Double) -> Void)? = preparing.map { report in
            { @Sendable fraction in report(fraction * loadShare) }
        }
        let samples = try await Self.loadSamples(
            url: url,
            channelMode: kit.audioInputConfig.channelMode,
            deadline: FileReadDeadline.forDecoding(url, durationSeconds: duration),
            progress: loading
        )
        try Task.checkCancellation()
        let energies = ProbeAudioExtractor.measure(samples: samples, sampleRate: Double(WhisperKit.sampleRate))
        handlers.onWindowEnergies?(energies.map { $0.energy })
        handlers.onWorkProfile?(VoicedProfile(samples: samples, sampleRate: Double(WhisperKit.sampleRate)))
        preparing?(Self.measuredStep)
        // A run told its language decodes in it whatever this hears; the answer only says whether it was right.
        let heard = options.language == nil || (options.checksNamedLanguage && options.task == .transcribe)
            ? await probeLanguage(kit: kit, samples: samples, energies: energies, progress: preparing)
            : nil
        let probed = options.language == nil ? heard : nil
        preparing?(Self.preparedStep)
        try Task.checkCancellation()
        let pin = WhisperLanguagePin.resolve(requested: options.language, probed: probed)
        var decoding = Self.decodingOptions(for: options, pin: pin)
        // This transcriber owns its kit, but a run abandoned after a cancel can still be decoding
        // against the same decoder while the run that took its slot installs these.
        kit.textDecoder.logitsFilters = applyInitialPrompt(
            options.initialPrompt,
            to: &decoding,
            tokenizer: kit.tokenizer,
            isModelMultilingual: kit.textDecoder.isModelMultilingual
        )

        struct DiscoveryState {
            var builder = StreamingPartialBuilder()
            var sawFirstSegments = false
            var checkingSignOffs = false
        }
        let discovery = OSAllocatedUnfairLock(initialState: DiscoveryState())
        let tracking = handlers.onProgress.map { onProgress in
            PieceProgress(
                sampleRate: WhisperKit.sampleRate,
                windowSamples: kit.featureExtractor.windowSamples ?? Constants.defaultWindowSamples,
                onLines: handlers.onLines
            ) { seconds in
                if !discovery.withLock({ $0.checkingSignOffs }) { onProgress(seconds) }
            }
        }
        if !handlers.observesNothing {
            kit.segmentDiscoveryCallback = { @Sendable segments in
                let (isFirst, text) = discovery.withLock { state -> (Bool, String?) in
                    if state.checkingSignOffs { return (false, nil) }
                    let isFirst = !state.sawFirstSegments
                    state.sawFirstSegments = true
                    guard handlers.onPartial != nil else { return (isFirst, nil) }
                    for segment in segments {
                        state.builder.add(seek: segment.seek, text: segment.text)
                    }
                    return (isFirst, state.builder.tail())
                }
                if isFirst {
                    handlers.onPreparing?(1)
                    handlers.onStage?(.transcribing)
                }
                if let onPartial = handlers.onPartial, let text {
                    onPartial(text)
                }
                if let onLines = handlers.onLines, let seek = segments.map(\.seek).min() {
                    if let tracking, let chunk = tracking.chunk(ofSeek: seek) {
                        tracking.heard(Self.lines(of: segments, chunk: chunk), seek: seek)
                    } else {
                        let lines = Self.lines(of: segments, chunk: nil)
                        if !lines.isEmpty { onLines(lines) }
                    }
                }
                if let tracking, tracking.isPlanned {
                    if let seek = segments.map(\.seek).min() { tracking.windowDecoded(seek: seek) }
                } else if let onProgress = handlers.onProgress, !discovery.withLock({ $0.checkingSignOffs }),
                          let latest = Self.absolutePosition(for: segments) {
                    onProgress(latest)
                }
            }
        }
        defer { kit.segmentDiscoveryCallback = nil }

        let decodeOptions = decoding
        let probedPin = options.language == nil && options.task == .transcribe && kit.textDecoder.isModelMultilingual
            ? pin.language : nil
        let windows = probedPin.map { _ in WindowLanguages() }
        // WhisperKit predates Sendable; its own async calls already run this kit off the actor.
        nonisolated(unsafe) let decoder = kit
        let lost = LostAudio()
        lost.noteShortRead(Double(samples.count) / Double(WhisperKit.sampleRate), of: duration)
        let decoded = await LanguageHearingKit.$windows.withValue(windows) {
            await StreamingTranscriptionSession.withLiveComputePolicy {
                await CallYield.shared.during {
                    await WhisperChunks.transcribe(
                        samples, options: decodeOptions, kit: decoder,
                        signOffs: Self.stageProgress(.checkingSignOffs, of: samples, handlers: handlers) { discovery.withLock { $0.checkingSignOffs = true } },
                        tracking: tracking, lost: lost
                    )
                }
            }
        }
        // Each chunk swallows its own cancellation: a cancelled run lands here as a short result.
        try Task.checkCancellation()
        if !discovery.withLock({ $0.checkingSignOffs }) {
            handlers.onProgress?(Double(samples.count) / Double(WhisperKit.sampleRate))
        }

        guard let outcomes = decoded else {
            ParolaLog.error(
                .engineWhisperKit, "engine returned no results",
                Self.emptyResultFields(model: modelName, url: url)
            )
            throw ParolaError.transcriptionFailed(FixedFailureText.noResults)
        }
        guard !outcomes.isEmpty else {
            ParolaLog.error(
                .engineWhisperKit, "engine returned an empty result set",
                Self.emptyResultFields(model: modelName, url: url)
            )
            throw ParolaError.transcriptionFailed(FixedFailureText.emptyResultSet)
        }

        // The rescue decodes a window on its own, whose offsets would read as the run's progress.
        kit.segmentDiscoveryCallback = nil
        let detect: LanguageSwitches.Detect = { window in
            let detected = try await StreamingTranscriptionSession.withLiveComputePolicy {
                try await decoder.detectLangauge(audioArray: window)
            }
            return detected.langProbs.mapValues { exp(Double($0)) }
        }
        let checking = Self.stageProgress(.checkingLanguages, of: samples, handlers: handlers)
        let segments = try await Self.segments(
            of: outcomes, in: samples, options: decodeOptions, energies: energies,
            timeTokenBegin: kit.tokenizer?.specialTokens.timeTokenBegin,
            switches: probedPin.map { (pinned: $0, detect: detect, windows: windows?.all ?? [], progress: checking) }
        ) { window, greedy in
            let redecoded = await StreamingTranscriptionSession.withLiveComputePolicy {
                await decoder.transcribe(audioArrays: [window], decodeOptions: greedy, callback: nil)
            }
            guard let heard = redecoded.first ?? nil else {
                try Task.checkCancellation()
                lost.add(seconds: Double(window.count) / Double(WhisperKit.sampleRate))
                throw ParolaError.transcriptionFailed(FixedFailureText.noResults)
            }
            return heard.flatMap(\.segments)
        }
        try Task.checkCancellation()
        let detectedLanguage = outcomes.last?.language ?? options.language ?? "auto"

        // durationSeconds comes from the source asset, not the engine: TranscriptionSession fills it in.
        var transcript = Transcript(
            segments: segments.chronologicallyOrdered(),
            language: detectedLanguage,
            modelName: modelName,
            sourceURL: url,
            languageDetection: WhisperLanguagePin.detection(
                requested: options.language,
                probed: probed,
                ranAs: detectedLanguage,
                canDetect: kit.textDecoder.isModelMultilingual
            ),
            skippedAudio: lost.skipped
        )
        transcript.isLanguageConfirmed = WhisperLanguagePin.confirmed(
            requested: options.language, heard: heard, isMultilingual: kit.textDecoder.isModelMultilingual
        )
        return transcript
    }

    /// `energies` measure the whole recording, so a blank window is decoded again only where it is loud for this file.
    /// `switches` is set when a probe pinned the run's language, so a stretch spoken in another one can be heard for it.
    /// `timeTokenBegin` lets a window that opened past speech have that speech decoded.
    static func segments(
        of outcomes: [TranscriptionResult],
        in samples: [Float],
        options: DecodingOptions,
        energies: [ProbeWindowEnergy],
        timeTokenBegin: Int? = nil,
        switches: (
            pinned: String, detect: LanguageSwitches.Detect, windows: [WindowLanguages.Heard], progress: LanguageSwitches.Progress?
        )? = nil,
        redecode: @escaping BlankFallbackRescue.Decode
    ) async throws -> [TranscriptSegment] {
        let floor = SilentRepetitions.floor(forWindows: energies.map(\.energy))
        let rescue: BlankFallbackRescue.Decode = { window, options in
            try await BlankFallbackRescue.rescued(
                try await redecode(window, options), in: window, options: options, decode: redecode
            )
        }
        var raw: [TranscriptionSegment] = []
        let starts = outcomes.flatMap { $0.segments.map(\.start) }
        for result in outcomes {
            let kept = options.language == nil ? result.language : nil
            raw += try await LanguageHearingKit.$kept.withValue(kept) {
                var segments = result.segments
                if let timeTokenBegin {
                    segments = try await SkippedOpeningRescue.rescued(
                        segments, in: samples, options: options, timeTokenBegin: timeTokenBegin, decode: redecode
                    )
                }
                let rescued = try await BlankFallbackRescue.rescued(
                    segments, in: samples, options: options, speechFloor: floor, decode: redecode
                )
                return try await PhraseLoops.redecoded(
                    rescued, in: samples, options: options, following: starts, decode: redecode
                )
            }
        }
        if let switches {
            raw = try await LanguageSwitches.redecoded(
                raw, in: samples, pinned: switches.pinned, windows: switches.windows, options: options,
                progress: switches.progress, detect: switches.detect, decode: rescue
            )
        }
        return raw.enumerated().map { WhisperSegmentMapping.segment($1, id: $0) }
    }

    /// A check's own stage, entered as it starts, and its progress on the recording's seconds. A run that can't
    /// show the stage hears nothing of the check: its progress would start again from zero with nothing to say why.
    /// `entered` runs once, just before the stage is announced.
    static func stageProgress(
        _ stage: TranscribeStage, of samples: [Float], handlers: TranscribeHandlers, entered: (@Sendable () -> Void)? = nil
    ) -> (@Sendable (Double) -> Void)? {
        guard let onStage = handlers.onStage else { return nil }
        let seconds = Double(samples.count) / Double(WhisperKit.sampleRate)
        let announced = OSAllocatedUnfairLock(initialState: false)
        return { fraction in
            let entering = announced.withLock { announced in
                defer { announced = true }
                return !announced
            }
            if entering {
                entered?()
                onStage(stage)
            }
            handlers.onProgress?(fraction * seconds)
        }
    }

    /// Leans on WhisperKit's own silence/fallback defaults rather than restating them here — see
    /// `WhisperDecodingFallbackTests`, which pins this call site's output against them.
    static func decodingOptions(
        for options: TranscriptionOptions,
        pin: (language: String?, detectLanguage: Bool)
    ) -> DecodingOptions {
        DecodingOptions(
            verbose: options.verbose,
            task: options.task == .translate ? .translate : .transcribe,
            language: pin.language,
            detectLanguage: pin.detectLanguage,
            skipSpecialTokens: true,
            wordTimestamps: options.wordTimestamps,
            chunkingStrategy: .vad
        ).applying(options.whisperDecoding)
    }

    /// `transcribe(audioPaths:)` is this load followed by `transcribe(audioArrays:)`, and its own
    /// half of that pair is the unbounded read the wedge sampled. Doing the load here puts the
    /// largest read of the run under the same deadline as every other one.
    static func loadSamples(
        url: URL,
        channelMode: AudioInputConfig.ChannelMode,
        deadline: Duration,
        sliceSeconds: Double = loadSliceSeconds,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> [Float] {
        let stop = OSAllocatedUnfairLock(initialState: false)
        let read = await withTaskCancellationHandler {
            await BoundedFileRead.run(deadline: deadline) {
                Result {
                    try readSamples(
                        path: url.path, channelMode: channelMode, sliceSeconds: sliceSeconds,
                        isCancelled: { stop.withLock { $0 } }, progress: progress
                    )
                }
            }
        } onCancel: {
            stop.withLock { $0 = true }
        }
        try Task.checkCancellation()
        guard case .done(let loaded) = read else {
            stop.withLock { $0 = true }
            throw ParolaError.fileReadTimedOut(name: url.lastPathComponent)
        }
        let samples: [Float]
        switch loaded {
        case .success(let decoded): samples = decoded
        case .failure(let error): throw ParolaError.audioLoadFailed(url, underlying: String(describing: error))
        }
        guard !samples.isEmpty else {
            throw ParolaError.audioLoadFailed(url, underlying: "the decoder returned no samples")
        }
        return samples
    }

    /// Seconds of the file converted at a time; WhisperKit's own loader takes the same slice.
    private static let loadSliceSeconds = 600.0
    /// What `preparing` has reached once the samples are read, and once the loudness is measured; the language probe has the rest.
    static let loadShare = 0.6
    static let measuredStep = 0.65
    /// Where `preparing` waits for the first decode to land; it reads 1 only as the transcribing stage is entered.
    static let preparedStep = 0.95
    /// Seconds of audio the result's room is reserved for, so a header that lies about its length can't ask for the moon.
    static let reservedSeconds = 8.0 * 3600

    /// WhisperKit's `loadAudioAsFloatArray`, but the result is sized once, where growing it copied the whole file again
    /// at each doubling (a 3.5 h video peaked at 2.35 GB resident), and each slice reports how far the file is read.
    static func readSamples(
        path: String, channelMode: AudioInputConfig.ChannelMode, sliceSeconds: Double = loadSliceSeconds,
        isCancelled: () -> Bool = { false }, progress: (@Sendable (Double) -> Void)?
    ) throws -> [Float] {
        guard FileManager.default.fileExists(atPath: path) else {
            throw WhisperError.loadAudioFailed("Resource path does not exist \(path)")
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false)
        let rate = file.fileFormat.sampleRate
        guard rate > 0, rate.isFinite else { return [] }
        let duration = Double(file.length) / rate
        var samples: [Float] = []
        let expected = duration.isFinite ? min(max(duration, 0), reservedSeconds) : 0
        samples.reserveCapacity(Int(expected * Double(WhisperKit.sampleRate)) + WhisperKit.sampleRate)
        if rate == Double(WhisperKit.sampleRate), file.fileFormat.channelCount == 1 {
            try readUntilEnd(file, into: &samples, sliceFrames: AVAudioFrameCount(sliceSeconds * rate), isCancelled: isCancelled, progress: progress)
            return samples
        }
        var time = 0.0
        while time < duration {
            if isCancelled() { throw CancellationError() }
            let end = min(time + sliceSeconds, duration)
            try autoreleasepool {
                let buffer = try AudioProcessor.loadAudio(fromFile: file, channelMode: channelMode, startTime: time, endTime: end)
                samples.append(contentsOf: AudioProcessor.convertBufferToArray(buffer: buffer))
            }
            time = end
            progress?(min(1, time / duration))
        }
        return samples
    }

    /// A file already at Whisper's rate is read as it is. A read can come back short of what it asked for, as the last
    /// of an hour's 600 s slices did by 968 frames, so it reads on until the file ends.
    private static func readUntilEnd(
        _ file: AVAudioFile, into samples: inout [Float], sliceFrames: AVAudioFrameCount,
        isCancelled: () -> Bool, progress: (@Sendable (Double) -> Void)?
    ) throws {
        let length = file.length
        guard length > 0 else { return }
        while file.framePosition < length {
            if isCancelled() { throw CancellationError() }
            let start = file.framePosition
            let wanted = AVAudioFrameCount(min(Int64(max(sliceFrames, 1)), length - start))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: wanted) else {
                throw WhisperError.loadAudioFailed("Unable to create audio buffer")
            }
            do {
                try file.read(into: buffer, frameCount: wanted)
            } catch {
                // An MP3 or AAC file's length can be an estimate, and a read past the last packet throws where it should come back empty.
                guard start > 0, Double(length - start) < file.fileFormat.sampleRate else { throw error }
                break
            }
            guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { break }
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            progress?(min(1, Double(file.framePosition) / Double(length)))
        }
    }

    /// Reads the length back off the file header, which only a run that already failed pays for.
    private static func emptyResultFields(model: String, url: URL) -> [LogField: LogValue] {
        var fields: [LogField: LogValue] = [.model: .safe(ModelToken(model))]
        if let seconds = FileAudioSource(url: url).synchronousDuration() {
            fields[.audioSeconds] = .seconds(seconds)
        }
        return fields
    }

    /// `seek` already carries the within-chunk window offset that `start`/`end` also carry (a chunk
    /// spanning two windows would double-count it), so the batch's minimum `start` backs it out.
    static func absolutePosition(for segments: [TranscriptionSegment]) -> Double? {
        guard let windowOffset = segments.map({ Double($0.start) }).min() else { return nil }
        return segments.map { Double($0.seek) / Double(WhisperKit.sampleRate) + Double($0.end) - windowOffset }.max()
    }

    /// A segment's `start` counts from its chunk; without the chunk's place, its window's stands in for it. A chunk is heard a
    /// little past its cut, and what it hears there is the next one's to hand over.
    static func lines(of segments: [TranscriptionSegment], chunk: Range<Double>?) -> [LiveLine] {
        let windowOffset = segments.map { Double($0.start) }.min() ?? 0
        return segments.compactMap { segment in
            let text = SpokenText.normalized(segment.text)
            guard !text.isEmpty else { return nil }
            let window = Double(segment.seek) / Double(WhisperKit.sampleRate) - windowOffset
            let start = max(0, (chunk?.lowerBound ?? window) + Double(segment.start))
            if let chunk, start >= chunk.upperBound { return nil }
            return LiveLine(start: start, text: text)
        }
    }

    private static let languageProbeWindows = 5

    private func probeLanguage(
        kit: WhisperKit,
        samples: [Float],
        energies: [ProbeWindowEnergy],
        progress: (@Sendable (Double) -> Void)? = nil
    ) async -> LanguageDetection? {
        guard kit.textDecoder.isModelMultilingual else { return nil }
        let probe = Self.probeSamples(from: samples, energies: energies)
        guard !probe.isEmpty else { return nil }
        let windowSamples = kit.featureExtractor.windowSamples ?? Constants.defaultWindowSamples
        let offsets = Self.probeWindowOffsets(in: probe, windowSamples: windowSamples)
        // Loudest window first, so a probe cut short by cancellation has read the best evidence.
        nonisolated(unsafe) let detector = kit
        let readings = await WhisperLanguageVote.readings(windowCount: offsets.count) { index in
            defer { progress?(Self.measuredStep + (Self.preparedStep - Self.measuredStep) * Double(index + 1) / Double(offsets.count)) }
            let window = Array(probe[offsets[index]..<min(probe.count, offsets[index] + windowSamples)])
            guard !window.isEmpty, let detected = try? await StreamingTranscriptionSession.withLiveComputePolicy({ try await detector.detectLangauge(audioArray: window) }) else { return nil }
            return WhisperLanguageReading(
                language: detected.language,
                confidence: detected.langProbs[detected.language].map { exp(Double($0)) } ?? 0
            )
        }
        let decided = WhisperLanguageVote.decide(readings)
        if decided == nil {
            ParolaLog.info(
                .engineWhisperKit, "language probe inconclusive", [.count: .int(readings.count)]
            )
        }
        let first = offsets.first ?? 0
        let loudest = Array(probe[first..<min(probe.count, first + windowSamples)])
        return await ShortClipLanguage.checked(
            decided, readings: readings, isShort: probe.count < 2 * windowSamples, speaks: LanguageSwitches.spokenLanguages
        ) { language in
            let decoded = await StreamingTranscriptionSession.withLiveComputePolicy {
                await detector.transcribe(audioArrays: [loudest], decodeOptions: ShortClipLanguage.options(language), callback: nil)
            }
            return (decoded.first ?? nil)?.flatMap(\.segments) ?? []
        }
    }

    /// Windows tiling the probe, or overlapping halves when it is too short to tile twice —
    /// one reading has nothing to check itself against.
    static func probeWindowOffsets(in samples: [Float], windowSamples: Int) -> [Int] {
        let spacing = samples.count >= 2 * windowSamples ? windowSamples : windowSamples / 2
        return SpeechWindowFinder.loudestWindowOffsets(
            in: samples, windowLength: windowSamples, limit: languageProbeWindows,
            hopLength: spacing, minimumSpacing: spacing
        )
    }

    /// The loudest stretches back to back, so a speaker who starts at minute nine is still heard.
    static func probeSamples(
        from samples: [Float],
        energies: [ProbeWindowEnergy],
        sampleRate: Double = Double(WhisperKit.sampleRate)
    ) -> [Float] {
        let ranges = ProbeWindowPlanner.pick(from: energies).map { window in
            let start = min(samples.count, Int(window.start * sampleRate))
            return start..<min(samples.count, start + Int(window.duration * sampleRate))
        }
        var probe: [Float] = []
        probe.reserveCapacity(ranges.reduce(0) { $0 + $1.count })
        for range in ranges { probe.append(contentsOf: samples[range]) }
        return probe
    }
}

struct WhisperLanguageReading: Hashable, Sendable {
    var language: String
    var confidence: Double
}

/// Weighs one language reading per probe window. A window of room tone reads as a confident
/// language all the same — Czech, Russian, whatever the noise resembles — so no single window is
/// trusted: a winner is detected once a second reading survives the confidence filter and it carries
/// a clear majority of the confidence. On its own a reading has to be near-certain to count as
/// detected; otherwise it still pins the run, but as an assumption. A close call pins nothing and
/// the run detects per chunk as it did before.
enum WhisperLanguageVote {
    static let minimumConfidence = 0.1
    static let lead = 1.25
    /// 0.85; measured on the turbo model between 0.45 (white noise) and 0.98+ (clean speech).
    static let certainty = 0.85

    static func decide(_ readings: [WhisperLanguageReading]) -> LanguageDetection? {
        let tally = Tally(readings)
        guard let best = tally.ranked.first else { return nil }
        guard let runnerUp = tally.ranked.dropFirst().first else {
            if tally.counted > 1 || best.mass >= certainty { return .detected(best.code) }
            return .assumed(best.code)
        }
        guard best.mass >= runnerUp.mass * lead else { return nil }
        return .detected(best.code)
    }

    /// A detected language that the unread windows, each read at full confidence, could no longer overturn.
    static func isSettled(_ readings: [WhisperLanguageReading], unread: Int) -> Bool {
        let tally = Tally(readings)
        guard let best = tally.ranked.first else { return false }
        let second = tally.ranked.dropFirst().first?.mass ?? 0
        guard best.mass >= lead * (second + Double(unread)) else { return false }
        return decide(readings) == .detected(best.code)
    }

    /// Reads windows in order until the vote is settled, so stopping early never changes what `decide` says.
    static func readings(
        windowCount: Int,
        isolation: isolated (any Actor)? = #isolation,
        read: (Int) async -> WhisperLanguageReading?
    ) async -> [WhisperLanguageReading] {
        var readings: [WhisperLanguageReading] = []
        for index in 0..<windowCount {
            if Task.isCancelled { break }
            if let reading = await read(index) { readings.append(reading) }
            if isSettled(readings, unread: windowCount - index - 1) { break }
        }
        return readings
    }

    private struct Tally {
        struct Entry {
            var code: String
            var mass = 0.0
        }

        var ranked: [Entry] = []
        var counted = 0

        init(_ readings: [WhisperLanguageReading]) {
            var entries: [String: Entry] = [:]
            for reading in readings where reading.confidence >= WhisperLanguageVote.minimumConfidence {
                let code = reading.language.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !code.isEmpty else { continue }
                entries[code, default: Entry(code: code)].mass += reading.confidence
                counted += 1
            }
            ranked = entries.values.sorted { $0.mass == $1.mass ? $0.code < $1.code : $0.mass > $1.mass }
        }
    }
}

/// Whisper re-detects the language on every VAD chunk when `detectLanguage` is on, and a quiet
/// chunk lands anywhere — Greek inside an Italian file. One probe up front pins the whole run.
enum WhisperLanguagePin {
    static func resolve(
        requested: String?,
        probed: LanguageDetection?
    ) -> (language: String?, detectLanguage: Bool) {
        if let requested { return (requested, false) }
        if let code = probed?.code, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (code, false)
        }
        return (nil, true)
    }

    /// What the run can tell the user about its language. Nothing when they named it, and nothing
    /// from an English-only model, which was never choosing.
    static func detection(
        requested: String?,
        probed: LanguageDetection?,
        ranAs language: String,
        canDetect: Bool
    ) -> LanguageDetection? {
        guard requested == nil, canDetect else { return nil }
        if let probed, probed.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .assumed(language)
        }
        return probed ?? .assumed(language)
    }

    /// Whether the recording was heard to be in the language the run was told; nil when it was told none. No clear answer is a no, and an
    /// English-only model can't answer.
    static func confirmed(requested: String?, heard: LanguageDetection?, isMultilingual: Bool) -> Bool? {
        guard requested != nil || !isMultilingual else { return nil }
        guard let requested, let heard, !heard.isAssumed, !base(heard.code).isEmpty else { return false }
        return base(heard.code) == base(requested)
    }

    /// "it" of "it-IT".
    private static func base(_ code: String) -> String {
        String(code.lowercased().prefix { $0.isLetter })
    }
}
