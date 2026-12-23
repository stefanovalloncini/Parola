import CoreML
import Foundation
import os
import FluidAudio

/// Cohere Transcribe 2.0 Nano through FluidAudio's `CoherePipeline`, on files and finished takes only.
actor CohereTranscriber: Transcriber {
    static let engineID = EngineID.cohere
    static let capabilities = EngineCapabilities.cohereDefaults

    /// The repo's INT8-encoder build, with the FP16 decoder and the word timestamp heads.
    static let filesFolder = "q8"
    static let repoFiles: [String] = ModelNames.CohereTranscribe.requiredModelsWithWordTimestamps.sorted().map {
        "\(filesFolder)/\($0)" + ($0.hasSuffix(".mlmodelc") ? "/" : "")
    }

    private let modelStore: ModelStore
    private var loadedModel: String?
    private var models: CoherePipeline.LoadedModels?
    private let pipeline = CoherePipeline()
    private let signposter = OSSignposter(subsystem: "app.parola.core", category: "engine.cohere")

    init(modelStore: ModelStore) {
        self.modelStore = modelStore
    }

    nonisolated static func filesURL(for model: String, in store: ModelStore) -> URL {
        store.installedURL(for: model).appendingPathComponent(filesFolder, isDirectory: true)
    }

    nonisolated static func languageRejection(_ language: String, model: String) -> ParolaError {
        .languageNotKnown(LanguageRejection(model: model, language: language))
    }

    func load(model: String) async throws {
        if loadedModel == model, models != nil { return }
        let interval = signposter.beginInterval("load", "model=\(model, privacy: .public)")
        defer { signposter.endInterval("load", interval) }
        models = nil
        loadedModel = nil
        FluidAudioLocalOnly.apply()
        guard ModelCatalog.shippedVariant(id: model)?.engineID == Self.engineID else { throw ParolaError.modelNotFound(model) }
        guard modelStore.isInstalled(model) else {
            ParolaLog.error(.engineCohere, "model \(ModelToken(model)) is not on disk")
            throw ParolaError.modelLoadFailed(model, underlying: "The model's files are missing.")
        }
        let folder = Self.filesURL(for: model, in: modelStore)
        do {
            let loaded = try await CoherePipeline.loadModels(
                encoderDir: folder, decoderDir: folder, vocabDir: folder, model: .transcribe2Nano, wordTimestamps: true
            )
            guard loaded.alignment != nil else {
                throw CohereAsrError.modelNotFound("The word timestamp heads did not load.")
            }
            models = loaded
            loadedModel = model
        } catch {
            if isCancellation(error) { throw CancellationError() }
            ParolaLog.error(.engineCohere, "model \(ModelToken(model)) failed to load", [.error: .error(error)])
            throw EngineFailure.wrapping(error, engine: "Cohere Transcribe", step: .loading, model: model)
        }
    }

    func transcribe(
        url: URL,
        options: TranscriptionOptions,
        handlers: TranscribeHandlers
    ) async throws -> Transcript {
        guard let models, let modelName = loadedModel else {
            ParolaLog.fault(.engineCohere, "transcribe called with no model loaded")
            throw ParolaError.engineLoadFailed(FixedFailureText.engineModelNotLoaded)
        }
        if let language = options.language, !Self.capabilities.supportedLanguages.allows(language) {
            ParolaLog.notice(.engineCohere, "rejected language \(LanguageToken(language))")
            throw Self.languageRejection(language, model: modelName)
        }
        if options.task == .translate {
            ParolaLog.notice(.engineCohere, "rejected translate: unsupported")
            throw ParolaError.unsupportedForEngine(FixedFailureText.cannotTranslate(Self.engineID.displayName))
        }
        let language = Self.cohereLanguage(options.language)
        let interval = signposter.beginInterval("transcribe", "model=\(modelName, privacy: .public)")
        defer { signposter.endInterval("transcribe", interval) }

        handlers.onStage?(.preparingAudio)
        let startedAt = ContinuousClock.now
        let chunks: [CohereWindows.Decoded]
        let duration: Double
        let lost = LostAudio()
        do {
            let audio = try Self.decodedAudio(from: url)
            defer { audio.cleanup() }
            duration = Double(audio.sampleCount) / Double(CohereWindows.sampleRate)
            lost.noteShortRead(duration, of: FileAudioSource(url: url).synchronousDuration())
            let ranges = try CohereWindows.plan(sampleCount: audio.sampleCount) { try Self.samples(of: audio, from: $0, count: $1) }
            handlers.onStage?(.transcribing)
            chunks = try await decode(ranges, of: audio, models: models, language: language, handlers: handlers, lost: lost)
        } catch {
            if isCancellation(error) { throw CancellationError() }
            var fields: [LogField: LogValue] = [
                .model: .safe(ModelToken(modelName)),
                .elapsed: .duration(startedAt.duration(to: .now)),
                .error: .error(error),
            ]
            if let seconds = FileAudioSource(url: url).synchronousDuration() {
                fields[.audioSeconds] = .seconds(seconds)
            }
            ParolaLog.error(.engineCohere, "transcribe failed", fields)
            throw EngineFailure.wrapping(error, engine: "Cohere Transcribe", step: .transcribing)
        }

        let words = CohereWindows.inOrder(
            chunks.flatMap {
                CohereLoops.cut(CohereWindows.words(in: $0, spaceless: CohereWindows.isSpaceless($0.text, language: language)))
            },
            duration: duration
        )
        let segments = CohereWindows.segments(from: words, includeWords: options.wordTimestamps)
        let resolved = ParakeetTranscriber.resolvedLanguage(for: segments, options: options, model: modelName)
        return Transcript(
            segments: segments,
            language: resolved.language,
            modelName: modelName,
            sourceURL: url,
            languageDetection: resolved.detection,
            skippedAudio: lost.skipped
        )
    }

    /// Nil on Auto: the model hears the language itself.
    nonisolated static func cohereLanguage(_ code: String?) -> CohereAsrConfig.Language? {
        code.flatMap { CohereAsrConfig.Language(rawValue: $0.lowercased()) }
    }

    static func decodedAudio(from url: URL) throws -> DiskBackedAudioSampleSource {
        try ParakeetTranscriber.decodedAudio(from: url)
    }

    private static func samples(of source: some AudioSampleSource, from start: Int, count: Int) throws -> [Float] {
        var samples = [Float](repeating: 0, count: count)
        try samples.withUnsafeMutableBufferPointer { buffer in
            try source.copySamples(into: buffer.baseAddress!, offset: start, count: count)
        }
        return samples
    }

    private func decode(
        _ ranges: [Range<Int>],
        of audio: some AudioSampleSource,
        models: CoherePipeline.LoadedModels,
        language: CohereAsrConfig.Language?,
        handlers: TranscribeHandlers,
        lost: LostAudio
    ) async throws -> [CohereWindows.Decoded] {
        var partial = StreamingPartialBuilder()
        var decoded: [CohereWindows.Decoded] = []
        for range in ranges where range.count >= CohereWindows.shortestChunkSamples {
            let samples = try Self.samples(of: audio, from: range.lowerBound, count: range.count)
            for chunk in try await decode(samples, at: range, models: models, language: language, lost: lost) {
                decoded.append(chunk)
                partial.add(seek: chunk.range.lowerBound, text: chunk.text)
                if !chunk.text.isEmpty { handlers.onLines?([LiveLine(start: chunk.timeOffset, text: chunk.text)]) }
            }
            handlers.onPartial?(partial.tail())
            handlers.onProgress?(Double(range.upperBound) / Double(CohereWindows.sampleRate))
        }
        return decoded
    }

    /// One window, or its two halves when the whole of it fills the decoder, which drops what is said after that point.
    private func decode(
        _ samples: [Float],
        at range: Range<Int>,
        models: CoherePipeline.LoadedModels,
        language: CohereAsrConfig.Language?,
        lost: LostAudio
    ) async throws -> [CohereWindows.Decoded] {
        let whole = try await decodeOnce(samples, at: range, models: models, language: language)
        guard whole.filled else { return [whole.chunk] }
        guard let cut = CohereWindows.halfway(in: samples) else {
            Self.noteLostEnd(of: whole.chunk, in: lost)
            return [whole.chunk]
        }
        let middle = range.lowerBound + cut
        let head = try await decodeOnce(Array(samples[..<cut]), at: range.lowerBound..<middle, models: models, language: language)
        let tail = try await decodeOnce(Array(samples[cut...]), at: middle..<range.upperBound, models: models, language: language)
        for half in [head, tail] where half.filled { Self.noteLostEnd(of: half.chunk, in: lost) }
        return [head.chunk, tail.chunk]
    }

    private static func noteLostEnd(of chunk: CohereWindows.Decoded, in lost: LostAudio) {
        let seconds = CohereWindows.lostEnd(of: chunk)
        ParolaLog.notice(
            .engineCohere, "a window filled the decoder and lost its end",
            [.offset: .seconds(chunk.end - seconds), .audioSeconds: .seconds(seconds)]
        )
        lost.add(seconds: seconds)
    }

    private func decodeOnce(
        _ samples: [Float],
        at range: Range<Int>,
        models: CoherePipeline.LoadedModels,
        language: CohereAsrConfig.Language?
    ) async throws -> (chunk: CohereWindows.Decoded, filled: Bool) {
        try Task.checkCancellation()
        let result = try await pipeline.transcribe(audio: samples, models: models, language: language, transcriptMode: .verbatim)
        if result.alignmentError != nil {
            ParolaLog.notice(.engineCohere, "word timing fell short in a window", [.count: .int(result.tokenTimings?.count ?? 0)])
        }
        return (CohereWindows.Decoded(range: range, text: result.text, timings: result.tokenTimings ?? []), result.cappedWindows > 0)
    }

    func unload() async {
        models = nil
        loadedModel = nil
    }

    func loadedModelName() async -> String? { loadedModel }
}
