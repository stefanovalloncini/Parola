import Foundation

public enum ParolaError: LocalizedError, CustomStringConvertible, Sendable {
    case modelNotFound(String)
    case unknownModel(String, suggestion: String?)
    case policyRestricted(String)
    case featureDisabled(ParolaFeature)
    case modelDownloadFailed(String, underlying: String)
    /// `neededBytes` includes the spare room a download leaves; nothing was fetched or created.
    case notEnoughDiskSpace(model: String, neededBytes: Int64, freeBytes: Int64, volume: String)
    case modelChecksumMismatch(file: String, expected: String, got: String)
    case audioLoadFailed(URL, underlying: String)
    /// Nothing at the path: deleted, moved, or on a volume that isn't mounted right now.
    case fileMissing(URL)
    case transcriptionFailed(String)
    /// An engine or the speaker detection that gave up on its library's error, with what a person can do about it.
    case engineFailed(EngineFailure)
    /// An engine or the speaker model that couldn't load: the same for every file, so a queue waits on it.
    case engineLoadFailed(String)
    /// A downloaded model whose files didn't load, as a damaged download's don't; downloading it again is the way out.
    case modelLoadFailed(String, underlying: String)
    /// A file no engine could decode — a raw CoreAudio/AVFoundation OSStatus isn't actionable, so
    /// the caller reports this instead and keeps the underlying error in the log line only.
    case unreadableFile(name: String, reason: String?)
    /// A read that never came back. The syscall cannot be interrupted, so the thread it parked is
    /// abandoned and the run gives up rather than waiting on a file it may never reach.
    case fileReadTimedOut(name: String)
    /// A file in a folder macOS guards, which it hasn't let Parola read: refused, or still asking the user.
    case fileAccessNotAllowed(name: String, folder: GuardedFolder)
    case unsupportedAudioFormat(String)
    case captureUnavailable(String)
    /// A link yt-dlp couldn't fetch; kept apart from `captureUnavailable` so it never reads as a capture failure.
    case linkDownloadFailed(LinkDownloadFailure)
    case invalidLanguage(String)
    case ioError(String)
    case engineNotRegistered(String)
    case unsupportedForEngine(String)
    case languageNotKnown(LanguageRejection)

    public var description: String {
        switch self {
        case .modelNotFound(let name):
            return "Model not found: \(name). Run `parola models download \(name)` first."
        case .unknownModel(let name, let suggestion):
            var text = "Unknown model \"\(name)\"."
            if let suggestion {
                text += " Did you mean \"\(suggestion)\"?"
            }
            return text
        case .policyRestricted(let detail):
            return detail
        case .featureDisabled(let feature):
            return "\(feature.displayName) is disabled in this deployment."
        case .modelDownloadFailed(let name, let underlying):
            return "Failed to download model \(name): \(underlying)"
        case .notEnoughDiskSpace(let model, let neededBytes, let freeBytes, let volume):
            let spare = ModelStore.spareDiskBytes
            return "\(model) needs \(Self.fileSize(neededBytes - spare)) of disk space plus \(Self.fileSize(spare)) to spare, "
                + "and \u{201C}\(volume)\u{201D} has \(Self.fileSize(freeBytes)) free. "
                + "Free up some space or choose another models folder."
        case .modelChecksumMismatch(let file, let expected, let got):
            return "Checksum mismatch for \(file): expected \(expected), got \(got)"
        case .audioLoadFailed(let url, let underlying):
            return "Failed to load audio at \(url.path): \(underlying)"
        case .fileMissing(let url):
            return "Parola couldn't find \(url.lastPathComponent)."
        case .transcriptionFailed(let reason), .engineLoadFailed(let reason):
            return "Transcription failed: \(reason)"
        case .engineFailed(let failure):
            return "\(failure.sentence) (\(failure.engine): \(failure.detail))"
        case .modelLoadFailed(let name, let underlying):
            return "Couldn't load the model \(name) (\(underlying)). Its files may be damaged; delete it and download it again."
        case .unreadableFile(let name, FixedFailureText.fileHasNoAudioTrack):
            return "\(name) has no audio track."
        case .unreadableFile(let name, let reason):
            return "Parola couldn't read \(name)." + (reason.map { " \($0)" } ?? "")
        case .fileReadTimedOut(let name):
            return "Parola couldn't read \(name) in time."
        case .fileAccessNotAllowed(let name, let folder):
            return "Parola wasn't allowed to read \(name). Let it use your \(folder.rawValue) folder in "
                + "System Settings › Privacy & Security › Files & Folders, then try again."
        case .unsupportedAudioFormat(let detail):
            return "Unsupported audio format: \(detail)"
        case .captureUnavailable(let reason):
            return "Audio capture unavailable: \(reason)"
        case .linkDownloadFailed(let failure):
            return failure.message
        case .invalidLanguage(let code):
            return "Invalid language code: \(code)"
        case .ioError(let reason):
            return reason
        case .engineNotRegistered(let id):
            return "Engine \"\(id)\" is not registered. Call ParolaCoreBootstrap.registerBuiltInEngines() before transcribing."
        case .unsupportedForEngine(let detail):
            return detail
        case .languageNotKnown(let rejection):
            return rejection.description
        }
    }

    public var errorDescription: String? { description }

    private static func fileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Sanitized rendering for diagnostics. Drops every associated value that
    /// could carry a path, a file name, or a laundered `localizedDescription`;
    /// echoes only values that pass an allowlist check.
    public var logKind: String {
        switch self {
        case .modelNotFound(let name):
            return "ParolaError.modelNotFound(\(LogAllowlist.modelID(name)))"
        case .unknownModel(let name, _):
            return "ParolaError.unknownModel(\(LogAllowlist.modelID(name)))"
        case .policyRestricted:
            return "ParolaError.policyRestricted"
        case .featureDisabled(let feature):
            return "ParolaError.featureDisabled(\(feature.rawValue))"
        case .modelDownloadFailed(let name, _):
            return "ParolaError.modelDownloadFailed(\(LogAllowlist.modelID(name)))"
        case .notEnoughDiskSpace:
            return "ParolaError.notEnoughDiskSpace"
        case .modelChecksumMismatch:
            return "ParolaError.modelChecksumMismatch"
        case .audioLoadFailed:
            return "ParolaError.audioLoadFailed"
        case .fileMissing:
            return "ParolaError.fileMissing"
        case .transcriptionFailed:
            return "ParolaError.transcriptionFailed"
        case .engineFailed(let failure):
            return "ParolaError.engineFailed(\(failure.step.rawValue), \(failure.cause.rawValue))"
        case .engineLoadFailed:
            return "ParolaError.engineLoadFailed"
        case .modelLoadFailed(let name, _):
            return "ParolaError.modelLoadFailed(\(LogAllowlist.modelID(name)))"
        case .unreadableFile:
            return "ParolaError.unreadableFile"
        case .fileReadTimedOut:
            return "ParolaError.fileReadTimedOut"
        case .fileAccessNotAllowed(_, let folder):
            return "ParolaError.fileAccessNotAllowed(\(folder.rawValue))"
        case .unsupportedAudioFormat:
            return "ParolaError.unsupportedAudioFormat"
        case .captureUnavailable:
            return "ParolaError.captureUnavailable"
        case .linkDownloadFailed(let failure):
            return "ParolaError.linkDownloadFailed(\(failure.logToken))"
        case .invalidLanguage(let code):
            return "ParolaError.invalidLanguage(\(LogAllowlist.languageCode(code)))"
        case .ioError:
            return "ParolaError.ioError"
        case .engineNotRegistered(let id):
            return "ParolaError.engineNotRegistered(\(LogAllowlist.engineID(id)))"
        case .unsupportedForEngine:
            return "ParolaError.unsupportedForEngine"
        case .languageNotKnown(let rejection):
            return "ParolaError.languageNotKnown(\(LogAllowlist.modelID(rejection.model)), \(LogAllowlist.languageCode(rejection.language)))"
        }
    }
}

/// URLSession surfaces a cancelled Swift task as `URLError(.cancelled)`, not `CancellationError`,
/// so download paths need both checks to report a user cancel as a cancel instead of a failure.
func isCancellation(_ error: any Error) -> Bool {
    if error is CancellationError { return true }
    return (error as? URLError)?.code == .cancelled
}
