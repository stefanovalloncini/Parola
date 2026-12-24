import Foundation
import ParolaCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// A failure already worded for the person, for code in ParolaCore that shows `localizedDescription` as it is.
struct PresentedFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The app's wording for the failures ParolaCore throws. Core keeps its English text for the CLI and MCP.
enum FailureText {
    nonisolated static func presented(_ error: any Error) -> any Error {
        if error is CancellationError || error is PresentedFailure { return error }
        return PresentedFailure(message: message(for: error))
    }

    nonisolated static func message(for error: any Error, bundle: Bundle = .main) -> String {
        if let text = known(error, bundle: bundle) { return text }
        ParolaLog.error(.diagnostics, "a failure Parola has no words for was shown", [.error: .error(error)])
        return String(localized: "Something unexpected went wrong. Try again, and restart Parola if it keeps happening.", bundle: bundle)
    }

    /// Nil for an error that has only a library's or the system's own words, so a caller can say what it was doing instead.
    nonisolated static func known(_ error: any Error, bundle: Bundle = .main) -> String? {
        switch error {
        case let error as ParolaError: return parola(error, bundle: bundle)
        case let error as DeliveryError: return delivery(error, bundle: bundle)
        case let error as DeliveryPayloadError: return payload(error, bundle: bundle)
        case let error as CaptureInterrupted:
            if error.reason == FixedFailureText.recordingDiskFull {
                return String(localized: "The recording stopped saving partway because the disk is full. What was saved is kept.", bundle: bundle)
            }
            return String(localized: "The recording stopped saving partway. What was saved is kept.", bundle: bundle)
        case let error as CloudLLMError: return cloud(error, bundle: bundle)
        case let error as CloudTranscriptionError: return cloudTranscription(error, bundle: bundle)
        case let error as OllamaError: return ollama(error, bundle: bundle)
        case is ReplyCutOff: return String(localized: "The reply was cut off because it got too long.", bundle: bundle)
        case let error as LanguageModelFactory.Failure:
            switch error {
            case .notAvailable(let text): return reason(text, bundle: bundle)
            }
        case let error as SummaryService.FailureReason:
            switch error {
            case .modelError(let error): return String(localized: "Summary failed: \(message(for: error, bundle: bundle))", bundle: bundle)
            }
        case let error as TranscriptChatSession.FailureReason:
            switch error {
            case .modelError(let error): return String(localized: "Chat failed: \(message(for: error, bundle: bundle))", bundle: bundle)
            }
        case let error as LibraryStore.LibraryError: return library(error, bundle: bundle)
        case let error as CardMetadataService.Failure: return cardMetadata(error, bundle: bundle)
        case let error as MicrophoneUnavailable: return reason(error.problem.text, bundle: bundle)
        case let error as StreamingCaptureFailed: return reason(error.text, bundle: bundle)
        #if os(macOS)
        case let error as EngineHelperError:
            switch error {
            case .transcriptionStopped: return String(localized: "Transcription stopped unexpectedly. Try again.", bundle: bundle)
            case .languageModelStopped: return String(localized: "The model stopped unexpectedly. Try again.", bundle: bundle)
            }
        case let error as LocalModelError: return localModel(error, bundle: bundle)
        #endif
        case let error as ConversationTrackFailure:
            let cause = message(for: error.underlying, bundle: bundle)
            return String(
                localized: "Parola couldn't read \(error.track.speaker)'s track (\(error.track.url.lastPathComponent)). \(cause)",
                bundle: bundle
            )
        default:
            if let text = appleIntelligence(error, bundle: bundle) { return text }
            let text = error.localizedDescription
            if let fixed = fixedReason(text, bundle: bundle) ?? patternedReason(text, bundle: bundle) { return fixed }
            return ownWords(of: error) ?? system(error, bundle: bundle)
        }
    }

    /// An error type Parola declares is worded for people already.
    private nonisolated static func ownWords(of error: any Error) -> String? {
        guard String(reflecting: type(of: error)).hasPrefix("Parola") else { return nil }
        return (error as? any LocalizedError)?.errorDescription
    }

    private nonisolated static func system(_ error: any Error, bundle: Bundle) -> String? {
        if ModelDownloadFailure.reason(for: error) == FixedFailureText.downloadDiskFull {
            return String(localized: "There's no space left. Free some up and try again.", bundle: bundle)
        }
        if error is URLError {
            let failure = NetworkFailure(error)
            return networkFailure(failure == .cancelled ? .other : failure, bundle: bundle)
        }
        let system = error as NSError
        switch (system.domain, system.code) {
        case (NSCocoaErrorDomain, NSFileReadNoPermissionError), (NSCocoaErrorDomain, NSFileWriteNoPermissionError),
             (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError), (NSPOSIXErrorDomain, Int(EACCES)),
             (NSPOSIXErrorDomain, Int(EPERM)), (NSPOSIXErrorDomain, Int(EROFS)):
            return String(localized: "Parola isn't allowed to use that file or folder. Check its permissions and try again.", bundle: bundle)
        case (NSCocoaErrorDomain, NSFileNoSuchFileError), (NSCocoaErrorDomain, NSFileReadNoSuchFileError),
             (NSPOSIXErrorDomain, Int(ENOENT)):
            return String(localized: "The file or folder isn't there anymore. Check whether it was moved or deleted.", bundle: bundle)
        case (NSCocoaErrorDomain, NSFileReadCorruptFileError), (NSCocoaErrorDomain, NSPropertyListReadCorruptError),
             (NSCocoaErrorDomain, NSCoderReadCorruptError), (NSCocoaErrorDomain, NSCoderValueNotFoundError):
            return String(localized: "The file is damaged or isn't in a format Parola can read.", bundle: bundle)
        default:
            return nil
        }
    }

    /// Apple Intelligence's own errors read as a type name and a code, so each kind gets words here.
    nonisolated static func appleIntelligence(_ error: any Error, bundle: Bundle = .main) -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *), let failure = error as? LanguageModelError {
            switch failure {
            case .contextSizeExceeded: return aiTooLong(bundle)
            case .rateLimited: return aiBusy(bundle)
            case .guardrailViolation, .refusal: return aiDeclined(bundle)
            case .unsupportedLanguageOrLocale: return aiLanguage(bundle)
            default: return aiFailed(bundle)
            }
        }
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *), let failure = error as? LanguageModelSession.Error {
            return failure == .concurrentRequests ? aiBusy(bundle) : aiFailed(bundle)
        }
        if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *), error is SystemLanguageModel.Error {
            return reason(FixedFailureText.appleIntelligencePreparing, bundle: bundle)
        }
        if #available(macOS 26.0, iOS 26.0, visionOS 26.0, *), let failure = error as? LanguageModelSession.GenerationError {
            switch failure {
            case .exceededContextWindowSize: return aiTooLong(bundle)
            case .assetsUnavailable: return reason(FixedFailureText.appleIntelligencePreparing, bundle: bundle)
            case .rateLimited, .concurrentRequests: return aiBusy(bundle)
            case .guardrailViolation, .refusal: return aiDeclined(bundle)
            case .unsupportedLanguageOrLocale: return aiLanguage(bundle)
            default: return aiFailed(bundle)
            }
        }
        #endif
        guard (error as NSError).domain.hasPrefix("FoundationModels.") else { return nil }
        return aiFailed(bundle)
    }

    private nonisolated static func aiTooLong(_ bundle: Bundle) -> String {
        String(localized: "This transcript is too long for Apple Intelligence.", bundle: bundle)
    }

    private nonisolated static func aiBusy(_ bundle: Bundle) -> String {
        String(localized: "Apple Intelligence is busy. Try again in a moment.", bundle: bundle)
    }

    private nonisolated static func aiDeclined(_ bundle: Bundle) -> String {
        String(localized: "Apple Intelligence wouldn't answer this request.", bundle: bundle)
    }

    private nonisolated static func aiLanguage(_ bundle: Bundle) -> String {
        String(localized: "Apple Intelligence doesn't support this language yet.", bundle: bundle)
    }

    private nonisolated static func aiFailed(_ bundle: Bundle) -> String {
        String(localized: "Apple Intelligence couldn't finish. Try again.", bundle: bundle)
    }

    /// For a card whose title already says the summary or chat failed: Core's "Summary failed:" and "Chat failed:" lead-ins are left off.
    nonisolated static func cardMessage(for error: any Error, bundle: Bundle = .main) -> String {
        if case .modelError(let cause)? = error as? SummaryService.FailureReason { return message(for: cause, bundle: bundle) }
        if case .modelError(let cause)? = error as? TranscriptChatSession.FailureReason { return message(for: cause, bundle: bundle) }
        return message(for: error, bundle: bundle)
    }

    /// A dictation take cut short whose saved part gave no text: the scratch file is gone unless History kept it.
    nonisolated static func dictationCut(_ error: CaptureInterrupted, audioKept: Bool, bundle: Bundle = .main) -> String {
        let why = reason(error.reason, bundle: bundle)
        return audioKept
            ? String(localized: "Dictation stopped saving partway (\(why)) and nothing could be transcribed. The audio is in History.", bundle: bundle)
            : String(localized: "Dictation stopped saving partway (\(why)) and nothing could be transcribed or kept.", bundle: bundle)
    }

    nonisolated static func message(for reason: DeliverySkipReason, bundle: Bundle = .main) -> String {
        switch reason {
        case .unknownDestination:
            return String(localized: "That destination is no longer in Send To settings.", bundle: bundle)
        case .notEnabled:
            return String(localized: "That destination is switched off.", bundle: bundle)
        case .unsupportedKind(let kind):
            return String(localized: "This version of Parola can't send to a \(kind) destination.", bundle: bundle)
        case .payloadUnavailable(let text):
            return String(localized: "Parola couldn't read the transcript to send. \(Self.reason(text, bundle: bundle))", bundle: bundle)
        case .givenUp(let name):
            return String(localized: "Parola stopped trying to send to \(name).", bundle: bundle)
        case .alreadySending(let name):
            return String(localized: "Parola is already sending that transcript to \(name).", bundle: bundle)
        case .rejected(_, let error):
            return message(for: error, bundle: bundle)
        }
    }

    /// The line beside a permission failure whose switch may already be on, for a grant that belongs to another build of Parola.
    nonisolated static func staleGrant(bundle: Bundle = .main) -> String {
        String(localized: "Already on? Parola's permission may be out of date.", bundle: bundle)
    }

    /// A reason Core already folded into a string: the fixed sentences it can carry are translated, anything else passes through.
    nonisolated static func reason(_ text: String, bundle: Bundle = .main) -> String {
        if let fixed = fixedReason(text, bundle: bundle) { return fixed }
        if let patterned = patternedReason(text, bundle: bundle) { return patterned }
        return text
    }

    // MARK: - ParolaError

    private nonisolated static func parola(_ error: ParolaError, bundle: Bundle) -> String {
        switch error {
        case .modelNotFound(let name):
            #if os(macOS)
            return String(localized: "The model \(name) isn't downloaded yet. Download it in Settings › Local Models.", bundle: bundle)
            #else
            return String(localized: "The model \(name) isn't downloaded yet. Download it in Settings › Models on device.", bundle: bundle)
            #endif
        case .unknownModel(let name, let suggestion):
            guard let suggestion else { return String(localized: "Unknown model “\(name)”.", bundle: bundle) }
            return String(localized: "Unknown model “\(name)”. Did you mean “\(suggestion)”?", bundle: bundle)
        case .policyRestricted(let detail):
            return reason(detail, bundle: bundle)
        case .featureDisabled(let feature):
            return String(localized: "\(featureName(feature, bundle: bundle)) is disabled in this deployment.", bundle: bundle)
        case .modelDownloadFailed(let name, let underlying):
            return modelDownload(name, underlying: underlying, bundle: bundle)
        case .notEnoughDiskSpace(let model, let neededBytes, let freeBytes, let volume):
            let spare = ModelStore.spareDiskBytes
            let sizes = String(
                localized: "\(model) needs \(AppFormat.byteSize(neededBytes - spare)) of disk space plus \(AppFormat.byteSize(spare)) to spare, and “\(volume)” has \(AppFormat.byteSize(freeBytes)) free.",
                bundle: bundle
            )
            #if os(macOS)
            return sizes + " " + String(localized: "Free up some space or choose another models folder.", bundle: bundle)
            #else
            return sizes + " " + String(localized: "Free up some space and try again.", bundle: bundle)
            #endif
        case .modelChecksumMismatch:
            return String(localized: "A downloaded file failed its integrity check. Download the model again.", bundle: bundle)
        case .audioLoadFailed(let url, let underlying):
            if underlying == FixedFailureText.videoMissing { return parola(.fileMissing(url), bundle: bundle) }
            let why = fixedReason(underlying, bundle: bundle) ?? patternedReason(underlying, bundle: bundle)
                ?? String(localized: "The file is damaged or isn't in a format Parola can read.", bundle: bundle)
            return String(localized: "Parola couldn't load the audio from \(url.lastPathComponent). \(why)", bundle: bundle)
        case .fileMissing(let url):
            return String(localized: "Parola couldn't find \(url.lastPathComponent).", bundle: bundle)
        case .transcriptionFailed(let text), .engineLoadFailed(let text):
            return String(localized: "Transcription failed: \(reason(text, bundle: bundle))", bundle: bundle)
        case .engineFailed(let failure):
            return reason(failure.sentence, bundle: bundle)
        case .languageNotKnown(let rejection):
            return languageNotKnown(rejection, bundle: bundle)
        #if os(macOS)
        case .modelLoadFailed(let name, FixedFailureText.modelFolderNotAllowed):
            return String(localized: "macOS didn't let Parola open \(modelDisplayName(name)) in your models folder. Allow the folder in System Settings → Privacy & Security → Files & Folders, then try again.", bundle: bundle)
        #endif
        case .modelLoadFailed(let name, _):
            return String(localized: "Parola couldn't load \(modelDisplayName(name)). Its files may be damaged, so download it again.", bundle: bundle)
        case .unreadableFile(_, FixedFailureText.fileHasNoAudioTrack):
            return String(localized: "This file has no audio track.", bundle: bundle)
        case .unreadableFile(let name, let text):
            let lead = String(localized: "Parola couldn't read \(name).", bundle: bundle)
            guard let text else { return lead }
            return lead + " " + reason(text, bundle: bundle)
        case .fileReadTimedOut(let name):
            return String(localized: "Parola couldn't read \(name) in time.", bundle: bundle)
        case .fileAccessNotAllowed(let name, let folder):
            let folderName = guardedFolderName(folder, bundle: bundle)
            return String(localized: "Parola wasn't allowed to read \(name). Let it use your \(folderName) folder in System Settings → Privacy & Security → Files & Folders, then try again.", bundle: bundle)
        case .unsupportedAudioFormat(let detail):
            return String(localized: "Unsupported audio format: \(detail)", bundle: bundle)
        case .captureUnavailable(let text):
            if text == FixedFailureText.systemAudioDidNotStart || text == FixedFailureText.appAudioDidNotStart {
                return reason(text, bundle: bundle)
            }
            return String(localized: "Audio capture unavailable: \(reason(text, bundle: bundle))", bundle: bundle)
        case .linkDownloadFailed(let failure):
            #if os(macOS)
            return AppModel.linkFailureMessage(failure, bundle: bundle)
            #else
            return error.localizedDescription
            #endif
        case .invalidLanguage(let code):
            return String(localized: "Invalid language code: \(code)", bundle: bundle)
        case .ioError(let text), .unsupportedForEngine(let text):
            return reason(text, bundle: bundle)
        case .engineNotRegistered:
            return String(localized: "This speech engine isn't available in this build.", bundle: bundle)
        }
    }

    private nonisolated static func languageNotKnown(_ rejection: LanguageRejection, bundle: Bundle) -> String {
        let model = modelDisplayName(rejection.model)
        let language = LanguageDisplay.midSentenceName(for: rejection.language) ?? rejection.language
        guard let alternative = rejection.alternative else {
            return String(localized: "\(model) can't transcribe \(language). Pick another model.", bundle: bundle)
        }
        return String(localized: "\(model) can't transcribe \(language). Pick a model that can, such as \(modelDisplayName(alternative)).", bundle: bundle)
    }

    /// The one wording for a model download that stopped: the model's name, what went wrong when it is known, and that a retry resumes unless a full disk took the room back.
    private nonisolated static func modelDownload(_ name: String, underlying: String, bundle: Bundle) -> String {
        let model = modelDisplayName(name, bundle: bundle)
        switch underlying {
        case FixedFailureText.downloadOffline:
            return offlineDownload(model: model, bundle: bundle)
        case FixedFailureText.downloadIntercepted:
            return String(localized: "Parola couldn't download \(model) because something on this network answers in place of the server. If the network has a login page, sign in there with your browser. Also check that the date is right, then try again.", bundle: bundle)
        case FixedFailureText.downloadCancelled:
            return String(localized: "The download was canceled.", bundle: bundle)
        #if os(macOS)
        case FixedFailureText.modelsFolderAway:
            return String(localized: "Your models folder is on a disk that isn't connected. Connect it, or choose another folder in Settings › Local Models.", bundle: bundle)
        case FixedFailureText.modelFetchedElsewhere:
            return String(localized: "Another program is downloading \(model). Stop it there, or wait until it is done.", bundle: bundle)
        #endif
        case FixedFailureText.downloadDiskFull:
            #if os(macOS)
            return String(localized: "Parola couldn't download \(model) because the disk is full. Free up some space or choose another models folder, then try again.", bundle: bundle)
            #else
            return String(localized: "Parola couldn't download \(model) because the device is full. Free up some space, then try again.", bundle: bundle)
            #endif
        default:
            let lead = String(localized: "Parola couldn't download \(model).", bundle: bundle)
            if let fixed = fixedReason(underlying, bundle: bundle) { return lead + " " + fixed }
            return lead + " " + String(localized: "Try again. The download picks up where it stopped.", bundle: bundle)
        }
    }

    nonisolated static func offlineDownload(model: String, bundle: Bundle = .main) -> String {
        String(localized: "Parola couldn't download \(model) because the network isn't reachable. Connect to the internet and try again. The download picks up where it stopped, and after that transcription runs offline.", bundle: bundle)
    }

    /// Downloaders name a model by its catalog id, its folder in the repo or its install directory.
    nonisolated static func modelDisplayName(_ name: String, bundle: Bundle = .main) -> String {
        if let model = SpeakerModel.allCases.first(where: { $0.name == name }) { return SpeakerModelDownloads.title(of: model, bundle: bundle) }
        return ModelCatalog.all.first {
            $0.id == name || $0.downloadSource.subpath == name || $0.downloadSource.installDirectory == name
        }?.displayName ?? name
    }

    private nonisolated static func guardedFolderName(_ folder: GuardedFolder, bundle: Bundle) -> String {
        switch folder {
        case .desktop: String(localized: "Desktop", bundle: bundle)
        case .documents: String(localized: "Documents", bundle: bundle)
        case .downloads: String(localized: "Downloads", bundle: bundle)
        }
    }

    private nonisolated static func featureName(_ feature: ParolaFeature, bundle: Bundle) -> String {
        switch feature {
        case .dictation: return String(localized: "Dictation", bundle: bundle)
        case .meetings: return String(localized: "Meeting recording", bundle: bundle)
        case .micRecording: return String(localized: "Microphone recording", bundle: bundle)
        case .liveCaptions: return String(localized: "Live Captions", bundle: bundle)
        case .youtube: return String(localized: "YouTube ingestion", bundle: bundle)
        case .batch: return String(localized: "Batch transcription", bundle: bundle)
        case .ai: return String(localized: "AI", bundle: bundle)
        case .automation: return String(localized: "Automation", bundle: bundle)
        case .watchedFolders: return String(localized: "Watched folders", bundle: bundle)
        case .destinations: return String(localized: "Send To", bundle: bundle)
        }
    }

    // MARK: - Delivery

    private nonisolated static func delivery(_ error: DeliveryError, bundle: Bundle) -> String {
        switch error {
        case .vaultUnavailable(let name, let path):
            let place = path.isEmpty ? name : path
            return String(localized: "Parola couldn't reach \(place). Pick the folder again in Send To settings.", bundle: bundle)
        case .writeFailed(let path, let text):
            return String(localized: "Parola couldn't write to \(path). \(text)", bundle: bundle)
        case .httpStatus(let name, let status, _) where status == 401 || status == 403:
            return String(localized: "\(name) didn't accept the key (HTTP \(status)). Check it in Send To settings.", bundle: bundle)
        case .httpStatus(let name, let status, let detail):
            return detail.isEmpty
                ? String(localized: "\(name) answered HTTP \(status).", bundle: bundle)
                : String(localized: "\(name) answered HTTP \(status). \(detail)", bundle: bundle)
        case .rateLimited(let name, _):
            let status = 429
            return String(localized: "\(name) answered HTTP \(status).", bundle: bundle)
        case .networkFailed(let host, let failure):
            return String(localized: "Parola couldn't reach \(host). \(networkFailure(failure, bundle: bundle))", bundle: bundle)
        case .missingSecret(let name):
            return String(localized: "\(name) has no saved key. Enter it again in Send To settings.", bundle: bundle)
        case .invalidSetup(let name, let problem):
            return String(localized: "\(name) isn't set up correctly. \(setupProblem(problem, bundle: bundle))", bundle: bundle)
        case .redirected(let name, let status):
            return String(localized: "\(name) has moved to another address (HTTP \(status)). Update its address in Send To settings.", bundle: bundle)
        case .pageNotReturned(let name):
            return String(localized: "\(name) didn't send back the new page, so Parola stopped rather than make a second one.", bundle: bundle)
        case .localApp(.notInstalled(let app)):
            return String(localized: "\(app) isn't installed on this Mac.", bundle: bundle)
        case .localApp(.permissionDenied(let app)):
            return String(localized: "Parola isn't allowed to control \(app). Allow it in System Settings, under Privacy & Security, then Automation.", bundle: bundle)
        case .localApp(.failed(let app, let reason)):
            return reason.isEmpty
                ? String(localized: "\(app) didn't take the note.", bundle: bundle)
                : String(localized: "\(app) didn't take the note. \(reason)", bundle: bundle)
        case .localApp(.unanswered(let app)):
            return String(localized: "\(app) took too long to answer. The note may already be there, so Parola won't send it again on its own.", bundle: bundle)
        case .partialDelivery(let name, let sent, let total, let underlying, _):
            return String(localized: "\(name) got \(sent) of \(total) blocks before it failed, and the page stays there. \(delivery(underlying, bundle: bundle))", bundle: bundle)
        }
    }

    private nonisolated static func networkFailure(_ failure: NetworkFailure, bundle: Bundle) -> String {
        switch failure {
        case .offline: return String(localized: "There is no internet connection.", bundle: bundle)
        case .timedOut: return String(localized: "The server took too long to answer.", bundle: bundle)
        case .cannotConnect: return String(localized: "The server refused the connection.", bundle: bundle)
        case .hostNotFound: return String(localized: "The address couldn't be found.", bundle: bundle)
        case .tlsFailed: return String(localized: "The server's certificate isn't trusted.", bundle: bundle)
        case .cancelled: return String(localized: "The send was canceled.", bundle: bundle)
        case .other: return String(localized: "The connection failed.", bundle: bundle)
        }
    }

    private nonisolated static func setupProblem(_ problem: SetupProblem, bundle: Bundle) -> String {
        switch problem {
        case .notionPage: return String(localized: "Paste the link of the Notion page to add transcripts under.", bundle: bundle)
        case .address(let error):
            switch error {
            case .empty: return String(localized: "Enter the webhook address.", bundle: bundle)
            case .notAURL: return String(localized: "That isn't a web address.", bundle: bundle)
            case .unsupportedScheme: return String(localized: "The address has to start with https:// or http://.", bundle: bundle)
            case .insecurePublicHost:
                return String(localized: "An address on the internet has to start with https://. Plain http:// is only for this Mac and your local network.", bundle: bundle)
            }
        }
    }

    private nonisolated static func payload(_ error: DeliveryPayloadError, bundle: Bundle) -> String {
        switch error {
        case .entryGone: return String(localized: "That transcript was deleted, so there is nothing to send.", bundle: bundle)
        }
    }

    // MARK: - AI

    private nonisolated static func cloudTranscription(_ error: CloudTranscriptionError, bundle: Bundle) -> String {
        switch error {
        case .missingKey(let service):
            return String(localized: "There's no API key for \(service). Add it in Settings › AI › AI Services.", bundle: bundle)
        case .refusedKey(let service):
            return String(localized: "\(service) refused the API key.", bundle: bundle)
        case .rejected(let service, let part, let count, let status, let message):
            let line = count > 1
                ? String(localized: "\(service) couldn't transcribe part \(part) of \(count) (HTTP \(status)), so the file has no transcript.", bundle: bundle)
                : String(localized: "\(service) couldn't transcribe the audio (HTTP \(status)), so the file has no transcript.", bundle: bundle)
            return [line, message].compactMap { $0 }.joined(separator: " ")
        case .unreachable(let service, let part, let count) where count > 1:
            return String(localized: "\(service) couldn't be reached while sending part \(part) of \(count), so the file has no transcript.", bundle: bundle)
        case .unreachable(let service, _, _):
            return String(localized: "\(service) couldn't be reached, so the file has no transcript.", bundle: bundle)
        case .timedOut(let service):
            return String(localized: "\(service) took too long to answer, so the file has no transcript.", bundle: bundle)
        case .unreadableAnswer(let service, let part, let count) where count > 1:
            return String(localized: "\(service) answered part \(part) of \(count) in a way Parola can't read, so the file has no transcript.", bundle: bundle)
        case .unreadableAnswer(let service, _, _):
            return String(localized: "\(service) answered in a way Parola can't read, so the file has no transcript.", bundle: bundle)
        case .partTooLarge(let service):
            return String(localized: "Part of the audio came out larger than \(service) accepts, so the file has no transcript.", bundle: bundle)
        case .redirected(let service, let from, let to):
            return String(localized: "\(service) answered with a redirect from \(from) to \(to). Parola won't send audio to a host you didn't choose, so the file has no transcript.", bundle: bundle)
        }
    }

    private nonisolated static func cloud(_ error: CloudLLMError, bundle: Bundle) -> String {
        switch error {
        case .missingAPIKey(let id):
            return String(localized: "No API key configured for \(providerName(id)).", bundle: bundle)
        case .requestFailed(.custom, let status, _) where status == 401 || status == 403:
            return String(localized: "The server refused the API key (HTTP \(status)).", bundle: bundle)
        case .requestFailed(let id, let status, _) where status == 401 || status == 403:
            return String(localized: "\(providerName(id)) refused the API key (HTTP \(status)).", bundle: bundle)
        case .requestFailed(.custom, let status, _):
            guard let detail = error.serverMessage else {
                return String(localized: "The server answered HTTP \(status).", bundle: bundle)
            }
            return String(localized: "The server answered HTTP \(status). \(detail)", bundle: bundle)
        case .requestFailed(let id, let status, _):
            return answered(providerName(id), status: status, detail: error.serverMessage, bundle: bundle)
        case .streamError(.custom, let text):
            return quoting(text, after: String(localized: "The server stopped before finishing its answer. Try again.", bundle: bundle), bundle: bundle)
        case .streamError(let id, let text):
            return stopped(providerName(id), saying: text, bundle: bundle)
        case .declined(.custom):
            return String(localized: "The server wouldn't answer this request.", bundle: bundle)
        case .declined(let id):
            return String(localized: "\(providerName(id)) wouldn't answer this request.", bundle: bundle)
        case .malformedResponse(.custom):
            return String(localized: "The server returned a malformed response.", bundle: bundle)
        case .malformedResponse(let id):
            return String(localized: "\(providerName(id)) returned a malformed response.", bundle: bundle)
        case .unsupportedProvider(let id):
            return String(localized: "Unsupported cloud provider: \(providerName(id)).", bundle: bundle)
        case .disabledByPolicy:
            return String(localized: "Cloud LLMs are disabled by your organization.", bundle: bundle)
        case .tokenBudgetExceeded(let id, let used, let limit):
            return String(localized: "This transcript is too long for \(providerName(id)) (\(used) tokens, limit \(limit)).", bundle: bundle)
        case .unreachable(.custom, let address):
            return String(localized: "The server isn't answering at \(address).", bundle: bundle)
        case .unreachable(let id, let address):
            return String(localized: "\(providerName(id)) isn't answering at \(address).", bundle: bundle)
        }
    }

    #if os(macOS)
    private nonisolated static func localModel(_ error: LocalModelError, bundle: Bundle) -> String {
        switch error {
        case .notDownloaded(let model):
            return String(localized: "\(model) isn't downloaded. Download it in Settings › AI › AI Services.", bundle: bundle)
        case .loadFailed(let model):
            return String(localized: "Parola couldn't load \(model). Delete it in Settings › AI › AI Services and download it again.", bundle: bundle)
        case .promptTooLong(let tokens, let limit):
            return String(localized: "The text is too long for the model: \(tokens) tokens, \(limit) at most.", bundle: bundle)
        case .generationFailed(let code):
            return String(localized: "The model stopped with error \(String(code)).", bundle: bundle)
        case .notInThisBuild:
            return error.localizedDescription
        }
    }
    #endif

    private nonisolated static func ollama(_ error: OllamaError, bundle: Bundle) -> String {
        let name = "Ollama"
        switch error {
        case .requestFailed(let status, _):
            return answered(name, status: status, detail: error.serverMessage, bundle: bundle)
        case .streamError(let text):
            return stopped(name, saying: text, bundle: bundle)
        case .malformedResponse:
            return String(localized: "\(name) returned a malformed response.", bundle: bundle)
        case .unreachable(let address):
            return String(localized: "\(name) isn't answering at \(address).", bundle: bundle)
        case .runsOnline(let model):
            return String(localized: "\(model) runs online. Parola now counts it as an online service.", bundle: bundle)
        }
    }

    private nonisolated static func stopped(_ name: String, saying text: String, bundle: Bundle) -> String {
        quoting(text, after: String(localized: "\(name) stopped before finishing its answer. Try again.", bundle: bundle), bundle: bundle)
    }

    private nonisolated static func quoting(_ text: String, after line: String, bundle: Bundle) -> String {
        guard text != FixedFailureText.streamError else { return line }
        return line + " " + String(localized: "It said: “\(text)”", bundle: bundle)
    }

    private nonisolated static func answered(_ name: String, status: Int, detail: String?, bundle: Bundle) -> String {
        guard let detail else { return String(localized: "\(name) answered HTTP \(status).", bundle: bundle) }
        return String(localized: "\(name) answered HTTP \(status). \(detail)", bundle: bundle)
    }

    private nonisolated static func providerName(_ id: CloudLLMProviderID) -> String {
        CloudLLMProviderInfo.info(for: id)?.displayName ?? id.description
    }

    private nonisolated static func cardMetadata(_ error: CardMetadataService.Failure, bundle: Bundle) -> String {
        switch error {
        case .tooShort: return String(localized: "This transcript is too short for a title and summary.", bundle: bundle)
        case .featureDisabled: return parola(.featureDisabled(.ai), bundle: bundle)
        }
    }

    // MARK: - Library

    private nonisolated static func library(_ error: LibraryStore.LibraryError, bundle: Bundle) -> String {
        switch error {
        case .notFound: return String(localized: "That transcript isn't in your library.", bundle: bundle)
        case .inTrash: return String(localized: "This transcript is in Recently Deleted. Restore it to open it.", bundle: bundle)
        case .notInTrash: return String(localized: "This transcript isn't in Recently Deleted.", bundle: bundle)
        case .staleContent:
            return String(localized: "This transcript changed while the edit was waiting to be saved.", bundle: bundle)
        }
    }

    // MARK: - Reasons

    private nonisolated static func fixedReason(_ text: String, bundle: Bundle) -> String? {
        if text == ParolaError.featureDisabled(.batch).description { return parola(.featureDisabled(.batch), bundle: bundle) }
        if text == ParolaError.featureDisabled(.ai).description { return parola(.featureDisabled(.ai), bundle: bundle) }
        if text == DeliveryPayloadError.entryGone("").errorDescription { return payload(.entryGone(""), bundle: bundle) }
        if text == LibraryStore.LibraryError.inTrash("").errorDescription { return library(.inTrash(""), bundle: bundle) }
        if text == CloudLLMError.disabledByPolicy.errorDescription { return cloud(.disabledByPolicy, bundle: bundle) }
        switch text {
        case FixedFailureText.fileIsEmpty:
            return String(localized: "The file is empty.", bundle: bundle)
        case FixedFailureText.fileStillOnline:
            return String(localized: "It's in iCloud or another online service and hasn't arrived yet. Try again when it has.", bundle: bundle)
        case FixedFailureText.cloudTranscriptionDisabled:
            return String(localized: "Your organization doesn't allow sending audio to an online service.", bundle: bundle)
        case FixedFailureText.fileIsCopyProtected:
            return String(localized: "The file is copy-protected.", bundle: bundle)
        case FixedFailureText.fileNeedsFFmpeg:
            return String(localized: "Parola needs ffmpeg to read this kind of file. Install it with Homebrew (brew install ffmpeg), or convert the file to .mp4.", bundle: bundle)
        case FixedFailureText.fileConversionFailed:
            return String(localized: "ffmpeg couldn't convert it. Convert the file to .mp4 and try again.", bundle: bundle)
        case FixedFailureText.audioPartlyUndecodable:
            #if os(macOS)
            return String(localized: "macOS can't decode part of its audio. Install ffmpeg with Homebrew (brew install ffmpeg) and try again.", bundle: bundle)
            #else
            return String(localized: "iOS can't decode part of its audio.", bundle: bundle)
            #endif
        case FixedFailureText.audioUndecodable:
            return String(localized: "macOS can't decode part of its audio, and ffmpeg couldn't either.", bundle: bundle)
        case FixedFailureText.fileTypeNotReadable:
            #if os(macOS)
            return String(localized: "macOS can't read this kind of file.", bundle: bundle)
            #else
            return String(localized: "iOS can't read this kind of file.", bundle: bundle)
            #endif
        case FixedFailureText.engineOutOfMemory:
            return String(localized: "Parola ran out of memory. Close some apps or pick a smaller model, then try again.", bundle: bundle)
        case FixedFailureText.engineDidNotStart:
            return String(localized: "The speech model couldn't start. Try again, or pick another model.", bundle: bundle)
        case FixedFailureText.engineStopped:
            return String(localized: "Transcription stopped unexpectedly. Try again.", bundle: bundle)
        case FixedFailureText.audioNotReadable:
            return String(localized: "The file is damaged or isn't in a format Parola can read.", bundle: bundle)
        #if os(macOS)
        case FixedFailureText.fileNotPermitted:
            return String(localized: "You don't have permission to open it. To change that, select the file in Finder and choose File › Get Info.", bundle: bundle)
        case FixedFailureText.speakersOutOfMemory:
            return String(localized: "Parola ran out of memory while detecting speakers. Close some apps and try again.", bundle: bundle)
        case FixedFailureText.speakerModelsDamaged:
            return String(localized: "The files for speaker detection may be damaged. Delete them in Settings › Local Models, then try again to download them.", bundle: bundle)
        case FixedFailureText.speakersNotDetected:
            return String(localized: "Parola couldn't detect the speakers. Try again.", bundle: bundle)
        case FixedFailureText.audioCopyNotWritten:
            return String(localized: "Parola couldn't write a working copy of the audio to your disk. Free up some space and try again.", bundle: bundle)
        #endif
        case FixedFailureText.noAudioToReplace:
            return String(localized: "This transcript has no audio to replace.", bundle: bundle)
        case FixedFailureText.modelDownloadsDisabled:
            return String(localized: "Model downloads are disabled by a managed policy.", bundle: bundle)
        case FixedFailureText.englishOnly:
            return String(localized: "Transcription is restricted to English by a managed policy.", bundle: bundle)
        case FixedFailureText.historyMustEndWithUserTurn:
            return String(localized: "The conversation has to end with your message.", bundle: bundle)
        case FixedFailureText.appleIntelligenceUnsupportedDevice:
            return String(localized: "This device doesn't support Apple Intelligence.", bundle: bundle)
        case FixedFailureText.appleIntelligenceOff:
            #if os(macOS)
            return String(localized: "Apple Intelligence is off. Turn it on in Settings to use this feature.", bundle: bundle)
            #else
            return String(localized: "Apple Intelligence is off. Turn it on in the Settings app.", bundle: bundle)
            #endif
        case FixedFailureText.appleIntelligencePreparing:
            return String(localized: "Apple Intelligence is still preparing its model. Try again in a little while.", bundle: bundle)
        case FixedFailureText.appleIntelligenceUnavailable:
            return String(localized: "Apple Intelligence isn't available right now.", bundle: bundle)
        case FixedFailureText.appleIntelligenceNeedsNewerOS:
            return String(localized: "Apple Intelligence needs macOS 26 or iOS 26 or newer.", bundle: bundle)
        case FixedFailureText.microphoneUnavailable, FixedFailureText.microphoneNotStarted:
            #if os(macOS)
            return String(localized: "The microphone isn't available. Check that Parola can use it in System Settings → Privacy & Security → Microphone.", bundle: bundle)
            #else
            return String(localized: "The microphone isn't available. Check that Parola can use it in Settings → Privacy & Security → Microphone.", bundle: bundle)
            #endif
        case FixedFailureText.microphoneMissing:
            return String(localized: "There's no microphone connected.", bundle: bundle)
        case FixedFailureText.microphoneSilent:
            #if os(macOS)
            return String(localized: "macOS isn't sending Parola any sound from the microphone. If Parola is already on in System Settings → Privacy & Security → Microphone, turn it off and on again.", bundle: bundle)
            #else
            return String(localized: "iOS isn't sending Parola any sound from the microphone. If Parola is already on in Settings → Privacy & Security → Microphone, turn it off and on again.", bundle: bundle)
            #endif
        case FixedFailureText.microphoneFormatUnusable:
            return String(localized: "Parola can't read this microphone's audio format. Pick another microphone in Settings.", bundle: bundle)
        case FixedFailureText.microphoneNoResponse:
            #if os(macOS)
            return String(localized: "The microphone didn't respond. Reconnect it or restart your Mac, then record again.", bundle: bundle)
            #else
            return String(localized: "The microphone didn't respond. Reconnect it or restart your device, then record again.", bundle: bundle)
            #endif
        case FixedFailureText.microphoneStoppedSending:
            return String(localized: "The microphone stopped sending audio.", bundle: bundle)
        case FixedFailureText.dictationMicStoppedInserted:
            return String(localized: "The microphone stopped; what you said before it was inserted.", bundle: bundle)
        case FixedFailureText.dictationStoppedInserted:
            return String(localized: "Dictation stopped early; what you said before it was inserted.", bundle: bundle)
        case FixedFailureText.systemAudioDidNotStart:
            return String(localized: "Parola couldn't start recording your Mac's audio. Try again.", bundle: bundle)
        case FixedFailureText.appAudioDidNotStart:
            return String(localized: "Parola couldn't start recording that app's audio. Try again.", bundle: bundle)
        case FixedFailureText.dictationHeldForLock:
            return String(localized: "Dictation stopped when your Mac locked or went to sleep. Parola didn't type anything.", bundle: bundle)
        case FixedFailureText.dictationModelReady:
            return String(localized: "The model is ready. Hold the key to dictate.", bundle: bundle)
        case FixedFailureText.speakerModelUnavailable:
            return String(localized: "The speaker labeling model isn't available.", bundle: bundle)
        case FixedFailureText.appleSpeechStoppedListening:
            return String(localized: "Apple Speech stopped listening.", bundle: bundle)
        case FixedFailureText.appleSpeechCouldNotStart:
            return String(localized: "Apple Speech couldn't start. Try again.", bundle: bundle)
        case "Apple Speech does not support translation":
            return String(localized: "This engine can't translate. Pick a Whisper model.", bundle: bundle)
        case FixedFailureText.engineModelNotLoaded, "Parakeet model not loaded", "Apple Speech engine not loaded":
            return String(localized: "The speech model isn't loaded.", bundle: bundle)
        case FixedFailureText.noResults, FixedFailureText.emptyResultSet:
            return String(localized: "The model didn't return any text.", bundle: bundle)
        default:
            return nil
        }
    }

    private nonisolated static func patternedReason(_ text: String, bundle: Bundle) -> String? {
        let policy = " engine is disabled by a managed policy."
        if text.hasPrefix("The "), text.hasSuffix(policy) {
            let name = String(text.dropFirst("The ".count).dropLast(policy.count))
            return String(localized: "The \(name) engine is disabled by a managed policy.", bundle: bundle)
        }
        for ending in [" does not support translation.", " does not support translation"] where text.hasSuffix(ending) {
            return String(localized: "This engine can't translate. Pick a Whisper model.", bundle: bundle)
        }
        if text.hasPrefix(FixedFailureText.appleSpeechNoModelPrefix), text.hasSuffix("."), !text.contains(":") {
            let locale = String(text.dropFirst(FixedFailureText.appleSpeechNoModelPrefix.count).dropLast())
            return String(localized: "Apple Speech has no model for \(locale).", bundle: bundle)
        }
        if text.hasPrefix(FixedFailureText.appleSpeechDownloadFailedPrefix),
           text.hasSuffix(FixedFailureText.appleSpeechDownloadFailedSuffix) {
            let locale = String(text.dropFirst(FixedFailureText.appleSpeechDownloadFailedPrefix.count)
                .dropLast(FixedFailureText.appleSpeechDownloadFailedSuffix.count))
            return String(localized: "Apple Speech couldn't download its model for \(locale). Check your connection and try again.", bundle: bundle)
        }
        let labels = " does not support speaker labels."
        if text.hasSuffix(labels) {
            return String(localized: "\(String(text.dropLast(labels.count))) can't label speakers.", bundle: bundle)
        }
        if text.hasPrefix("Parola document version "), text.hasSuffix(" is newer than this app understands.") {
            return String(localized: "This transcript was saved by a newer version of Parola.", bundle: bundle)
        }
        if text.hasPrefix("Failed to delete "), let colon = text.range(of: ": ") {
            return reason(String(text[colon.upperBound...]), bundle: bundle)
        }
        let download = "Failed to download model "
        if text.hasPrefix(download), let colon = text.range(of: ": ") {
            let name = String(text[text.index(text.startIndex, offsetBy: download.count)..<colon.lowerBound])
            return modelDownload(name, underlying: String(text[colon.upperBound...]), bundle: bundle)
        }
        let capture = "Audio capture unavailable: "
        if text.hasPrefix(capture) {
            return String(localized: "Audio capture unavailable: \(reason(String(text.dropFirst(capture.count)), bundle: bundle))", bundle: bundle)
        }
        let transcription = "Transcription failed: "
        if text.hasPrefix(transcription) {
            return String(localized: "Transcription failed: \(reason(String(text.dropFirst(transcription.count)), bundle: bundle))", bundle: bundle)
        }
        return nil
    }
}
