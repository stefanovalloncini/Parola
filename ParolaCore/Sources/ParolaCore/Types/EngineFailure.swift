@preconcurrency import FluidAudio
import Foundation
import SpeakerKit
@preconcurrency import WhisperKit

/// A speech engine, or the speaker detection, that gave up on its library's error: what a person can do about it, and that error's text.
public struct EngineFailure: Equatable, Codable, Sendable {
    public enum Step: String, Codable, Sendable {
        case loading, transcribing, loadingSpeakers, detectingSpeakers

        var isLoad: Bool { self == .loading || self == .loadingSpeakers }
        var isAboutSpeakers: Bool { self == .loadingSpeakers || self == .detectingSpeakers }
    }

    public enum Cause: String, Codable, Sendable {
        case outOfMemory, modelDamaged, audioUnreadable, other
    }

    public let engine: String
    public let step: Step
    public let cause: Cause
    /// The library's own words, for the command line; front ends show ``sentence``.
    public let detail: String

    public init(engine: String, step: Step, cause: Cause, detail: String) {
        self.engine = engine
        self.step = step
        self.cause = cause
        self.detail = detail
    }

    /// What happened and what to do, one of the sentences in ``FixedFailureText``.
    public var sentence: String {
        switch cause {
        case .outOfMemory: step.isAboutSpeakers ? FixedFailureText.speakersOutOfMemory : FixedFailureText.engineOutOfMemory
        case .audioUnreadable: FixedFailureText.audioNotReadable
        case .modelDamaged where step.isAboutSpeakers: FixedFailureText.speakerModelsDamaged
        case .modelDamaged, .other:
            if step.isAboutSpeakers {
                FixedFailureText.speakersNotDetected
            } else {
                step.isLoad ? FixedFailureText.engineDidNotStart : FixedFailureText.engineStopped
            }
        }
    }

    /// The next file would fail the same way, so a queue waits instead of emptying.
    public var stopsEveryFile: Bool { step.isLoad || cause == .outOfMemory }
}

extension EngineFailure {
    /// What an engine throws for `error`: one Parola declares as it is, damaged files as `modelLoadFailed`, which front ends offer to
    /// download again, and any other library's error as `engineFailed`.
    static func wrapping(_ error: any Error, engine: String, step: Step, model: String? = nil) -> any Error {
        if isCancellation(error) { return CancellationError() }
        if isParolaOwn(error) { return error }
        let failure = EngineFailure(engine: engine, step: step, cause: cause(of: error, step: step), detail: error.localizedDescription)
        if failure.cause == .modelDamaged, let model { return ParolaError.modelLoadFailed(model, underlying: failure.detail) }
        return ParolaError.engineFailed(failure)
    }

    /// A live decoder handed another engine's model.
    static func wrongModel(engine: String) -> ParolaError {
        .engineFailed(EngineFailure(engine: engine, step: .loading, cause: .other, detail: "the model belongs to another engine"))
    }

    /// What a live take that ended says: an error Parola declares in its own words, a library's as a plain sentence.
    static func takeText(for error: any Error) -> String {
        if case .engineFailed(let failure)? = error as? ParolaError { return failure.sentence }
        if isParolaOwn(error) { return error.localizedDescription }
        return cause(of: error, step: .transcribing) == .outOfMemory ? FixedFailureText.engineOutOfMemory : FixedFailureText.engineStopped
    }

    /// A library's error that crossed from the helper process has a type of Parola's around the library's text.
    private static func isParolaOwn(_ error: any Error) -> Bool {
        !(error is HelperErrorText) && String(reflecting: type(of: error)).hasPrefix("Parola")
    }

    static func cause(of error: any Error, step: Step) -> Cause {
        let chain = ModelDownloadFailure.causes(of: error)
        if chain.contains(where: isOutOfMemory) { return .outOfMemory }
        if step.isLoad, chain.contains(where: isDamagedModel) { return .modelDamaged }
        return chain.contains(where: isUnreadableAudio) ? .audioUnreadable : .other
    }

    private static func isOutOfMemory(_ error: any Error) -> Bool {
        if case .allocationFailed? = error as? ANEMemoryUtils.ANEMemoryError { return true }
        let system = error as NSError
        switch (system.domain, system.code) {
        case (NSPOSIXErrorDomain, Int(ENOMEM)), (NSOSStatusErrorDomain, memoryFull), ("MTLCommandBufferErrorDomain", metalOutOfMemory):
            return true
        default:
            let text = error.localizedDescription.lowercased()
            return ["out of memory", "outofmemory", "insufficient memory", "cannot allocate memory"].contains { text.contains($0) }
        }
    }

    private static let memoryFull = -108
    private static let metalOutOfMemory = 8

    /// Core ML answers missing and cut-short files with a dozen codes, 0 among them, so any error of its own counts while a model loads.
    private static func isDamagedModel(_ error: any Error) -> Bool {
        if (error as NSError).domain == "com.apple.CoreML" { return true }
        switch error {
        case AsrModelsError.modelNotFound, AsrModelsError.loadingFailed, AsrModelsError.modelCompilationFailed,
             ASRError.modelLoadFailed, ASRError.modelCompilationFailed, CohereAsrError.modelNotFound,
             DownloadError.modelMissing, DownloadError.networkDisabled, SpeakerKitError.modelUnavailable:
            return true
        default:
            return false
        }
    }

    private static func isUnreadableAudio(_ error: any Error) -> Bool {
        switch error {
        case is AudioConverterError, is AudioSourceError, ASRError.invalidAudioData, ASRError.streamingConversionFailed,
             ASRError.fileAccessFailed, CohereAsrError.invalidInput, WhisperError.loadAudioFailed, WhisperError.audioProcessingFailed:
            return true
        default:
            return ["com.apple.coreaudio.avfaudio", "AVFoundationErrorDomain"].contains((error as NSError).domain)
        }
    }
}

/// A language the picked model doesn't know, refused before anything is downloaded or heard.
public struct LanguageRejection: Equatable, Codable, Sendable {
    /// The model's catalog id, or its engine's name when the catalog has no such model.
    public let model: String
    public let language: String
    /// The languages the model does know, when they are few enough to list.
    public let known: [String]
    /// A model that knows the language, one on disk before one to download.
    public let alternative: String?

    public init(model: String, language: String, known: [String] = [], alternative: String? = nil) {
        self.model = model
        self.language = language
        self.known = known
        self.alternative = alternative
    }

    public var description: String {
        var message = Self.named(model)
        if !known.isEmpty {
            message += " only handles \(known == ["en"] ? "English" : known.sorted().joined(separator: ", ")) and"
        }
        message += " can't transcribe \"\(language)\"."
        if let alternative { message += " Pick a multilingual model such as \(Self.named(alternative))." }
        return message
    }

    /// A display name that already carries a parenthetical would read as a double bracket.
    private static func named(_ model: String) -> String {
        guard let variant = ModelCatalog.variant(id: model) else { return model }
        return variant.displayName.contains("(") ? variant.displayName : "\(variant.displayName) (\(variant.id))"
    }
}
