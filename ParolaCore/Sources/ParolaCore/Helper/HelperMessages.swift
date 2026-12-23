import Foundation

/// What the app sends the helper process.
enum HelperRequest: Codable, Sendable {
    case start(job: Int, work: HelperWork, languages: HelperLanguages)
    case cancel(job: Int)
    /// The app let go of the transcriber or model session `owner` names.
    case release(owner: Int)
    case ping(Int)
    case callActive(Bool)
}

/// One job for the helper. `owner` names the app's transcriber or model session, which the helper keeps its engine for.
enum HelperWork: Codable, Sendable {
    case loadSpeechModel(owner: Int, engine: EngineID, model: String, models: URL)
    case transcribe(owner: Int, engine: EngineID, model: String, models: URL, file: URL, options: TranscriptionOptions)
    case unloadSpeechModel(owner: Int)
    case loadLanguageModel(owner: Int, model: String, file: URL)
    case generate(owner: Int, model: String, file: URL, prompt: LocalPrompt, maxTokens: Int, sampling: LocalLanguageModel.Sampling)

    var owner: Int {
        switch self {
        case .loadSpeechModel(let owner, _, _, _), .transcribe(let owner, _, _, _, _, _), .unloadSpeechModel(let owner),
             .loadLanguageModel(let owner, _, _), .generate(let owner, _, _, _, _, _):
            owner
        }
    }
}

/// The app's languages, which macOS gives only to the app when the person set one for Parola alone.
struct HelperLanguages: Codable, Sendable, Equatable {
    let preferred: [String]
    let locale: String
}

/// What the helper sends the app. A job's events arrive in the order the helper sent them, its end last.
enum HelperEvent: Codable, Sendable {
    case started(job: Int)
    case progress(job: Int, HelperProgress)
    case finished(job: Int, Transcript?)
    case failed(job: Int, HelperFailure)
    case pong(Int)
    /// How many runs in the helper slow down while a call is on.
    case yieldingRuns(Int)
}

/// A job's progress: a transcription's handler calls, or a piece of a model's answer.
enum HelperProgress: Codable, Sendable {
    case partial(String)
    case lines([LiveLine])
    case progress(Double)
    case stage(TranscribeStage)
    case preparing(Double)
    case workProfile(VoicedProfile)
    case windowEnergies([Double])
    case text(String)
}

/// A job's error on its way to the app. The errors the app tells apart keep their type; the rest keep their text.
enum HelperFailure: Codable, Sendable {
    case cancelled
    /// The helper couldn't hand the job's answer back.
    case stopped
    case parola(ParolaErrorWire)
    case localModel(LocalModelError)
    case replyCutOff
    case addedModel(AddedModelProblem)
    case other(String)

    init(_ error: any Error) {
        if isCancellation(error) {
            self = .cancelled
        } else if let parola = (error as? ParolaError).flatMap(ParolaErrorWire.init) {
            self = .parola(parola)
        } else if let local = error as? LocalModelError {
            self = .localModel(local)
        } else if error is ReplyCutOff {
            self = .replyCutOff
        } else if let added = error as? AddedModelProblem {
            self = .addedModel(added)
        } else {
            self = .other(error.localizedDescription)
        }
    }

    var error: any Error {
        switch self {
        case .cancelled: CancellationError()
        case .stopped: HelperStopped()
        case .parola(let wire): wire.error
        case .localModel(let error): error
        case .replyCutOff: ReplyCutOff()
        case .addedModel(let problem): problem
        case .other(let text): HelperErrorText(text: text)
        }
    }
}

/// An error from the helper that the app has no type for, read by its text.
struct HelperErrorText: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

/// The `ParolaError` cases an engine throws.
enum ParolaErrorWire: Codable, Sendable {
    case modelNotFound(String)
    case modelDownloadFailed(String, underlying: String)
    case audioLoadFailed(URL, underlying: String)
    case fileMissing(URL)
    case transcriptionFailed(String)
    case engineFailed(EngineFailure)
    case engineLoadFailed(String)
    case modelLoadFailed(String, underlying: String)
    case unreadableFile(name: String, reason: String?)
    case fileReadTimedOut(name: String)
    case unsupportedAudioFormat(String)
    case invalidLanguage(String)
    case ioError(String)
    case engineNotRegistered(String)
    case unsupportedForEngine(String)
    case languageNotKnown(LanguageRejection)

    init?(_ error: ParolaError) {
        switch error {
        case .modelNotFound(let name): self = .modelNotFound(name)
        case .modelDownloadFailed(let name, let underlying): self = .modelDownloadFailed(name, underlying: underlying)
        case .audioLoadFailed(let url, let underlying): self = .audioLoadFailed(url, underlying: underlying)
        case .fileMissing(let url): self = .fileMissing(url)
        case .transcriptionFailed(let reason): self = .transcriptionFailed(reason)
        case .engineFailed(let failure): self = .engineFailed(failure)
        case .engineLoadFailed(let reason): self = .engineLoadFailed(reason)
        case .modelLoadFailed(let name, let underlying): self = .modelLoadFailed(name, underlying: underlying)
        case .unreadableFile(let name, let reason): self = .unreadableFile(name: name, reason: reason)
        case .fileReadTimedOut(let name): self = .fileReadTimedOut(name: name)
        case .unsupportedAudioFormat(let detail): self = .unsupportedAudioFormat(detail)
        case .invalidLanguage(let code): self = .invalidLanguage(code)
        case .ioError(let reason): self = .ioError(reason)
        case .engineNotRegistered(let id): self = .engineNotRegistered(id)
        case .unsupportedForEngine(let detail): self = .unsupportedForEngine(detail)
        case .languageNotKnown(let rejection): self = .languageNotKnown(rejection)
        default: return nil
        }
    }

    var error: ParolaError {
        switch self {
        case .modelNotFound(let name): .modelNotFound(name)
        case .modelDownloadFailed(let name, let underlying): .modelDownloadFailed(name, underlying: underlying)
        case .audioLoadFailed(let url, let underlying): .audioLoadFailed(url, underlying: underlying)
        case .fileMissing(let url): .fileMissing(url)
        case .transcriptionFailed(let reason): .transcriptionFailed(reason)
        case .engineFailed(let failure): .engineFailed(failure)
        case .engineLoadFailed(let reason): .engineLoadFailed(reason)
        case .modelLoadFailed(let name, let underlying): .modelLoadFailed(name, underlying: underlying)
        case .unreadableFile(let name, let reason): .unreadableFile(name: name, reason: reason)
        case .fileReadTimedOut(let name): .fileReadTimedOut(name: name)
        case .unsupportedAudioFormat(let detail): .unsupportedAudioFormat(detail)
        case .invalidLanguage(let code): .invalidLanguage(code)
        case .ioError(let reason): .ioError(reason)
        case .engineNotRegistered(let id): .engineNotRegistered(id)
        case .unsupportedForEngine(let detail): .unsupportedForEngine(detail)
        case .languageNotKnown(let rejection): .languageNotKnown(rejection)
        }
    }
}

/// Why a job that ran in the helper process ended without an answer.
public enum EngineHelperError: Error, LocalizedError, Equatable, Sendable {
    /// The helper crashed or stopped answering during a transcription.
    case transcriptionStopped
    /// The helper crashed or stopped answering while the downloaded language model worked.
    case languageModelStopped

    public var errorDescription: String? {
        switch self {
        case .transcriptionStopped: "Transcription stopped unexpectedly. Try again."
        case .languageModelStopped: "The model stopped unexpectedly. Try again."
        }
    }
}

/// The helper ended before the job did; the proxy names it for its own kind of job.
struct HelperStopped: Error {}

/// No helper could start for this launch, so the proxies run their engines in the app.
struct HelperUnavailable: Error {}

/// A job meant only for a helper that runs found none.
struct HelperNotRunning: Error {}

enum HelperCoding {
    static func encode(_ value: some Encodable) -> Data? {
        let encoder = JSONEncoder()
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        do {
            return try encoder.encode(value)
        } catch {
            ParolaLog.error(.models, "a message for the helper did not encode", [.error: .error(error)])
            return nil
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        do {
            return try decoder.decode(type, from: data)
        } catch {
            ParolaLog.error(.models, "a message from the helper did not decode", [.error: .error(error)])
            return nil
        }
    }
}
