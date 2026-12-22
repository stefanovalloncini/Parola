import Foundation
import CoreML
import os
@preconcurrency import WhisperKit

/// The language each decoded window was heard in, keyed by the text the window came out as.
final class WindowLanguages: Sendable {
    struct Heard: Sendable, Equatable {
        var text: String
        /// Whisper's language probabilities for the window, the likeliest few.
        var probabilities: [String: Double]
        /// Where in the take the window's audio was, for a window a live decode read.
        var inTake: ClosedRange<Double>?

        var language: String? { probabilities.max { $0.value < $1.value }?.key }
    }

    private struct State {
        var heard: [Heard] = []
        var window: ClosedRange<Double>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// The window the decode reads next, in the take's seconds; what is heard until the next one was heard over it.
    func entered(_ window: ClosedRange<Double>?) {
        state.withLock { $0.window = window }
    }

    func record(_ window: Heard) {
        state.withLock { state in
            var window = window
            window.inTake = window.inTake ?? state.window
            state.heard.append(window)
        }
    }

    var all: [Heard] { state.withLock { $0.heard } }

    /// What was heard since the last call.
    func drain() -> [Heard] {
        state.withLock { state in
            defer { state = State() }
            return state.heard
        }
    }
}

/// Tells the windows it decodes to `windows` as it reaches them, so a language heard over one is kept with where it was.
final class WindowNotingTask: TranscribeTask {
    private let windows: WindowLanguages

    init(
        noting windows: WindowLanguages,
        currentTimings: TranscriptionTimings,
        progress: Progress,
        audioEncoder: any AudioEncoding,
        featureExtractor: any FeatureExtracting,
        segmentSeeker: any SegmentSeeking,
        textDecoder: any TextDecoding,
        tokenizer: any WhisperTokenizer
    ) {
        self.windows = windows
        super.init(
            currentTimings: currentTimings, progress: progress, audioEncoder: audioEncoder, featureExtractor: featureExtractor,
            segmentSeeker: segmentSeeker, textDecoder: textDecoder, tokenizer: tokenizer
        )
    }

    override func windowPreprocess(for paddedAudio: any AudioProcessorOutputType, seek: Int, segmentSize: Int) async {
        let rate = Double(WhisperKit.sampleRate)
        windows.entered(StreamingRealtimeLoop.decodedFrom.map { $0 + Double(seek) / rate...$0 + Double(seek + segmentSize) / rate })
    }
}

/// When the decoder notes a window's language: as WhisperKit detects it, for a run that leaves the language to it; or
/// after the window is decoded, for a run pinned to one.
enum WindowHearing: Sendable {
    case detections(WindowLanguages)
    case pinnedWindows(WindowLanguages)
}

/// WhisperKit detects a window's language again on every retry, sampling it at the retry's temperature, so a live
/// decode that needed a retry can come out in a language drawn at random (fr on an Italian take) and write the
/// window in it. This decoder hears the language greedily every time, and keeps the runners-up WhisperKit drops. A run
/// pinned to one language can have each window's own language heard too, from the encoder output the window already
/// has, for one decoder step. Everything else is the decoder it wraps.
// Safe because one decode uses it at a time: a transcribe task decodes its windows in order, and a live session's
// decodes and checks run one after another.
final class GreedyLanguageDecoder: TextDecoding, @unchecked Sendable {
    static let keptLanguages = 4

    private var inner: any TextDecoding
    private let hearing: WindowHearing?
    /// The language of the window a decode retries part of, kept unless the part is heard clearly in another.
    private let kept: String?
    /// Hearing reads only the first position of its inputs and writes nothing back, so one set serves every window.
    private var hearingInputs: DecodingInputs?
    private var languageTokens: [(token: Int, code: String)]?

    init(wrapping inner: any TextDecoding, hearing: WindowHearing? = nil, keeping kept: String? = nil) {
        self.inner = inner
        self.hearing = hearing
        self.kept = kept
    }

    var tokenizer: WhisperTokenizer? {
        get { inner.tokenizer }
        set { inner.tokenizer = newValue }
    }

    var isModelMultilingual: Bool {
        get { inner.isModelMultilingual }
        set { inner.isModelMultilingual = newValue }
    }

    var logitsFilters: [any LogitsFiltering]? {
        get { inner.logitsFilters }
        set { inner.logitsFilters = newValue }
    }

    var supportsWordTimestamps: Bool { inner.supportsWordTimestamps }
    var logitsSize: Int? { inner.logitsSize }
    var kvCacheEmbedDim: Int? { inner.kvCacheEmbedDim }
    var kvCacheMaxSequenceLength: Int? { inner.kvCacheMaxSequenceLength }
    var windowSize: Int? { inner.windowSize }
    var embedSize: Int? { inner.embedSize }

    func predictLogits(_ inputs: any TextDecoderInputType) async throws -> TextDecoderOutputType? {
        try await inner.predictLogits(inputs)
    }

    func decodeText(
        from encoderOutput: any AudioEncoderOutputType,
        using decoderInputs: any DecodingInputsType,
        sampler tokenSampler: TokenSampling,
        options decoderOptions: DecodingOptions,
        callback: TranscriptionCallback?
    ) async throws -> DecodingResult {
        var result = try await inner.decodeText(
            from: encoderOutput, using: decoderInputs, sampler: tokenSampler, options: decoderOptions, callback: callback
        )
        if let weights = result.cache?.alignmentWeights, let start = inner.tokenizer?.specialTokens.startOfTranscriptToken,
           let prompt = decoderInputs.initialPrompt.firstIndex(of: start), prompt > 0 {
            result.cache?.alignmentWeights = Self.alignment(weights, from: prompt)
        }
        if case .pinnedWindows(let windows) = hearing, decoderOptions.language != nil, inner.isModelMultilingual,
           !SpokenText.normalized(result.text).isEmpty {
            let heard = try await languages(of: encoderOutput)
            if !heard.isEmpty { windows.record(.init(text: result.text, probabilities: heard)) }
        }
        return result
    }

    /// WhisperKit hands back a prompted window's tokens from start-of-transcript on, but its alignment with a row for each
    /// prompt token ahead of them, so each word was timed by the word that many tokens before it: with a list of words set,
    /// twenty words came out at one moment, and a chunk heard past its cut kept the wrong side of it.
    static func alignment(_ weights: MLMultiArray, from row: Int) -> MLMultiArray? {
        guard weights.shape.count == 2, let rows = weights.shape.first?.intValue, row < rows,
              let aligned = try? MLMultiArray(shape: weights.shape, dataType: weights.dataType, initialValue: FloatType(0)) else { return nil }
        let width = weights.shape[1].intValue * MemoryLayout<FloatType>.stride
        // A row can be padded, and not alike in both.
        let source = weights.strides[0].intValue * MemoryLayout<FloatType>.stride
        aligned.withUnsafeMutableBytes { to, strides in
            weights.withUnsafeBytes { from in
                for kept in 0..<(rows - row) {
                    to.baseAddress?.advanced(by: kept * strides[0] * MemoryLayout<FloatType>.stride)
                        .copyMemory(from: from.baseAddress! + (kept + row) * source, byteCount: width)
                }
            }
        }
        return aligned
    }

    func detectLanguage(
        from encoderOutput: any AudioEncoderOutputType,
        using decoderInputs: any DecodingInputsType,
        sampler tokenSampler: TokenSampling,
        options: DecodingOptions,
        temperature: FloatType
    ) async throws -> DecodingResult {
        let heard = try await languages(of: encoderOutput)
        guard let best = heard.max(by: { $0.value < $1.value }) else {
            return try await inner.detectLanguage(
                from: encoderOutput, using: decoderInputs, sampler: tokenSampler, options: options, temperature: temperature
            )
        }
        if case .detections(let windows) = hearing { windows.record(.init(text: "", probabilities: heard)) }
        let language = kept.map { best.value < LanguageSwitches.switchCertainty ? $0 : best.key } ?? best.key
        return DecodingResult(
            language: Constants.languageCodes.contains(language) ? language : Constants.defaultLanguageCode,
            languageProbs: heard.mapValues { Float(log($0)) },
            tokens: [], tokenLogProbs: [], text: "", avgLogProb: 0, noSpeechProb: 0, temperature: 0, compressionRatio: 0
        )
    }

    /// Whisper's language probabilities for an encoded window, the likeliest few: one decoder step from the
    /// start-of-transcript token, its logits read at the language tokens only.
    nonisolated(nonsending) func languages(of encoderOutput: any AudioEncoderOutputType) async throws -> [String: Double] {
        guard let tokenizer = inner.tokenizer, let encoded = encoderOutput as? MLMultiArray else { return [:] }
        let inputs = try hearingInputs
            ?? (prepareDecoderInputs(withPrompt: [tokenizer.specialTokens.startOfTranscriptToken]) as? DecodingInputs)
        guard let inputs else { return [:] }
        hearingInputs = inputs
        inputs.inputIds[0] = NSNumber(value: tokenizer.specialTokens.startOfTranscriptToken)
        inputs.cacheLength[0] = 0
        let output = try await inner.predictLogits(TextDecoderMLMultiArrayInputType(
            inputIds: inputs.inputIds, cacheLength: inputs.cacheLength, keyCache: inputs.keyCache, valueCache: inputs.valueCache,
            kvCacheUpdateMask: inputs.kvCacheUpdateMask, encoderOutputEmbeds: encoded,
            decoderKeyPaddingMask: inputs.decoderKeyPaddingMask
        )) as? TextDecoderMLMultiArrayOutputType
        guard let logits = output?.logits else { return [:] }
        let tokens = languageTokens ?? Self.languageTokens(of: tokenizer)
        languageTokens = tokens
        return Self.likeliest(tokens.map { ($0.code, Self.value(of: logits, at: $0.token)) }, limit: Self.keptLanguages)
    }

    static func languageTokens(of tokenizer: any WhisperTokenizer) -> [(token: Int, code: String)] {
        tokenizer.allLanguageTokens.sorted().compactMap { token in
            let code = tokenizer.decode(tokens: [token]).trimmingCharacters(in: CharacterSet(charactersIn: "<|>"))
            return code.isEmpty ? nil : (token, code)
        }
    }

    /// The softmax over the language logits, its `limit` likeliest.
    static func likeliest(_ logits: [(code: String, logit: Float)], limit: Int) -> [String: Double] {
        let finite = logits.filter { $0.logit.isFinite }
        guard let top = finite.map(\.logit).max() else { return [:] }
        let weights = finite.map { (code: $0.code, weight: exp(Double($0.logit - top))) }
        let total = weights.reduce(0) { $0 + $1.weight }
        return weights.sorted { $0.weight > $1.weight }.prefix(limit).reduce(into: [:]) { $0[$1.code] = $1.weight / total }
    }

    private static func value(of logits: MLMultiArray, at index: Int) -> Float {
        guard index < logits.count else { return -.infinity }
        switch logits.dataType {
        // Float16 has no Intel Mac form; there a half-precision array reads through `floatValue` below.
        #if arch(arm64)
        case .float16: return Float(logits.dataPointer.bindMemory(to: Float16.self, capacity: logits.count)[index])
        #endif
        case .float32: return logits.dataPointer.bindMemory(to: Float.self, capacity: logits.count)[index]
        default: return logits[index].floatValue
        }
    }
}

/// A kit whose decodes hear the language greedily, so a run that leaves it to Whisper doesn't draw one per retry, and
/// hear each window's language while a run asks for it through `windows`. A decode that retries part of a window keeps
/// the window's language through `kept`, since a part heard on its own can come out as any language.
final class LanguageHearingKit: WhisperKit {
    @TaskLocal static var windows: WindowLanguages?
    @TaskLocal static var kept: String?

    override func setupTranscribeTask(
        currentTimings: TranscriptionTimings,
        progress: Progress,
        audioProcessor: any AudioProcessing,
        audioEncoder: any AudioEncoding,
        featureExtractor: any FeatureExtracting,
        segmentSeeker: any SegmentSeeking,
        textDecoder: any TextDecoding,
        tokenizer: any WhisperTokenizer
    ) -> TranscribeTask {
        super.setupTranscribeTask(
            currentTimings: currentTimings, progress: progress, audioProcessor: audioProcessor, audioEncoder: audioEncoder,
            featureExtractor: featureExtractor, segmentSeeker: segmentSeeker,
            textDecoder: GreedyLanguageDecoder(
                wrapping: textDecoder, hearing: Self.windows.map { .pinnedWindows($0) }, keeping: Self.kept
            ),
            tokenizer: tokenizer
        )
    }
}
