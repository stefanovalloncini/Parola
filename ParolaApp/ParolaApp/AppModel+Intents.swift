import Foundation
import ParolaCore

enum IntentActionError: LocalizedError, Equatable {
    case recordingInProgress
    case batchInProgress
    case transcriptionInProgress
    case notRecording
    case notMedia
    case modelNotDownloaded(String)
    case libraryEmpty
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .recordingInProgress:
            return "Parola is recording right now. Stop the recording first."
        case .batchInProgress:
            return "Parola is running a batch right now. Wait for it to finish."
        case .transcriptionInProgress:
            return "Parola is already transcribing. Wait for it to finish."
        case .notRecording:
            return "No recording is running."
        case .notMedia:
            return "Pick an audio or video file."
        case .modelNotDownloaded(let name):
            return String(localized: "\(name) isn't downloaded on this Mac. Download it in Parola's settings, then run the shortcut again.")
        case .libraryEmpty:
            return "There's nothing in your library yet."
        case .cancelled:
            return "The work was canceled."
        case .failed(let message):
            return message
        }
    }
}

/// A Stop intent waiting on the take it stopped; one that names no take hears only outcomes that name none.
struct RecordingOutcomeWaiter {
    let id: UUID
    let takeID: Int?
    let continuation: CheckedContinuation<String, any Error>
}

/// A finished file run's hand-off to the library: the text it produced and the save still copying its media.
struct FileRunLanding {
    let runToken: Int
    let text: String
    let entry: Task<LibraryEntry, any Error>
}

/// A Shortcut's own model, language and speaker detection for one file run, and whether its transcript is kept.
struct FileRunChoices: Equatable {
    var settings: TranscribeFileRequest.Settings
    var savesToLibrary: Bool
}

/// The text of a run a Shortcut asked for alone, kept by its run token: nothing of it reached the library.
struct FileRunReply {
    let runToken: Int
    let text: String
}

/// Why a file run failed, kept by its run token: a run that failed out of sight leaves the phase as it was.
struct FileRunFailure {
    let runToken: Int
    let message: String
}

extension AppModel {

    func registerIntentPerformers() {
        IntentPerformers.library.withLock { $0 = library }
        IntentPerformers.transcribeFile = { [weak self] url, request in
            guard let self else { throw IntentActionError.cancelled }
            let text = try await self.transcribeFileFromIntent(url, request: request)
            return await PersonalDataHider(self).outgoing(text: text).text
        }
        IntentPerformers.installedModels = { [weak self] in
            self?.availableModels.filter(\.isInstalled).map(\.name) ?? []
        }
        IntentPerformers.startRecording = { [weak self] in
            guard let self else { throw IntentActionError.cancelled }
            try await self.startRecordingFromIntent()
        }
        IntentPerformers.stopRecording = { [weak self] in
            guard let self else { throw IntentActionError.cancelled }
            let text = try await self.stopRecordingFromIntent()
            return await PersonalDataHider(self).outgoing(text: text).text
        }
        IntentPerformers.startDictation = { [weak self] in self?.startDictationFromIntent() }
        IntentPerformers.stopDictation = { [weak self] in self?.stopDictationFromIntent() }
        IntentPerformers.openLatest = { [weak self] in
            guard let self else { throw IntentActionError.cancelled }
            let text = try await self.openLatestFromIntent()
            return await PersonalDataHider(self).outgoing(text: text).text
        }
        IntentPerformers.openEntry = { [weak self] id in
            guard let self else { throw IntentActionError.cancelled }
            _ = try await self.openEntryForIntent(id)
        }
        IntentPerformers.personalDataFinder = { [weak self] in
            self.flatMap { PersonalDataHider($0).finder }
        }
        IntentPerformers.exportSpec = { [weak self] format in
            self?.exportSpec(for: format) ?? ExportSpec.standard(for: format)
        }
        answersIntents = true
        syncIntentEntryTitle()
    }

    /// Shortcuts names an entry the way the library list does, AI title included when it is shown.
    func syncIntentEntryTitle() {
        guard answersIntents else { return }
        let showsAITitle = settings.showAITitles
        IntentPerformers.entryTitle.withLock { $0 = { LibraryEntryDisplay.listTitle(for: $0, showsAITitle: showsAITitle) } }
    }

    /// Opens the newest entry, whatever else is running: a take keeps recording on its own page.
    func openLatestFromIntent() async throws -> String {
        guard let latest = await library.list().first else { throw IntentActionError.libraryEmpty }
        return try await openEntryForIntent(latest.id)
    }

    private func openEntryForIntent(_ id: LibraryEntry.ID) async throws -> String {
        do {
            return try await openEntry(id).text
        } catch is CancellationError {
            throw IntentActionError.cancelled
        } catch {
            throw IntentActionError.failed(FailureText.message(for: error))
        }
    }

    /// Shortcuts can't answer the duplicate sheet, and the file's scope ends on return, so this waits for the media copy.
    /// A run for the text alone skips the duplicate check: it opens nothing and keeps nothing.
    func transcribeFileFromIntent(_ url: URL, request: TranscribeFileRequest = .appDefaults) async throws -> String {
        try ensureIntentCanStartFileRun()
        guard url.isFileURL, url.pathExtension.lowercased() != "parola", !Self.isSubtitleImport(url) else {
            throw IntentActionError.notMedia
        }
        let settings = request.applied(to: TranscribeFileRequest.Settings(
            model: self.settings.selectedModel, language: self.settings.selectedLanguage, detectsSpeakers: detectsSpeakers(in: .files)
        ))
        if request.namesModel, !isModelInstalled(settings.model) {
            throw IntentActionError.modelNotDownloaded(Self.modelLabel(settings.model))
        }
        introduction.defer()
        let windowGeneration = loadEntryGeneration
        var digest: String?
        if request.savesToLibrary {
            digest = await SourceDigest.digest(of: url, deadline: fileReadDeadline)
            if let digest, self.settings.duplicateImportPolicy != .transcribeAgain,
               let existing = await library.findEntry(digest: digest) {
                try ensureIntentCanStartFileRun()
                return try await openEntryForIntent(existing.id)
            }
        }
        try ensureIntentCanStartFileRun()
        beginFileTranscription(
            fileURL: url, translateOverride: nil, sourceDigest: digest, windowGeneration: windowGeneration,
            choices: request == .appDefaults ? nil : FileRunChoices(settings: settings, savesToLibrary: request.savesToLibrary)
        )
        guard let run = fileTranscribeTask else {
            throw IntentActionError.failed("Parola couldn't start transcribing \(url.lastPathComponent).")
        }
        let runToken = fileRunGeneration
        await run.value
        if let reply = fileRunReply, reply.runToken == runToken { return reply.text }
        guard let landing = fileRunLanding, landing.runToken == runToken else {
            if let failure = fileRunFailure, failure.runToken == runToken { throw IntentActionError.failed(failure.message) }
            throw IntentActionError.cancelled
        }
        let entry: LibraryEntry
        do {
            entry = try await landing.entry.value
        } catch {
            throw IntentActionError.failed(FailureText.message(for: error))
        }
        await awaitLandingSteps()
        if let audio = try? await library.load(entry.id).document.audioURL, sourceFileURL == url {
            movePlayback(to: audio)
        }
        return landing.text
    }

    /// Checked again after every await: a drop or a recording can start while the file hashes.
    private func ensureIntentCanStartFileRun() throws {
        if takeIsRunning { throw IntentActionError.recordingInProgress }
        if batchIsRunning { throw IntentActionError.batchInProgress }
        if transcribeTaskRunning { throw IntentActionError.transcriptionInProgress }
    }

    func startRecordingFromIntent() async throws {
        try await waitToStartTake(.microphone)
        startRecording(source: .microphone, wantsTranscript: true)
    }

    /// A start still waiting after this long is turned down, so no recording begins when nobody expects it any more.
    nonisolated static let finishingTakeWait: Duration = .seconds(30)

    /// For a caller told whether its take began: waits for one still finishing, then throws whatever would turn Record away.
    func waitToStartTake(_ source: RecordSource) async throws {
        guard features.isEnabled(source.feature) else {
            throw IntentActionError.failed(FailureText.message(for: ParolaError.featureDisabled(source.feature)))
        }
        let deadline = ContinuousClock.now + Self.finishingTakeWait
        while recording?.state == .finishing {
            guard ContinuousClock.now < deadline else {
                throw IntentActionError.failed(String(localized: "Parola is still saving the last recording. Try again when it finishes."))
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        try Task.checkCancellation()
        if recordingActive { throw IntentActionError.recordingInProgress }
        if quitPending { throw IntentActionError.cancelled }
    }

    func stopRecordingFromIntent() async throws -> String {
        guard takeIsRunning, let take = recording?.takeID else { throw IntentActionError.notRecording }
        makeActiveTakeTranscribe()
        stopTake()
        // A count-in, or a take that has captured nothing, ends on the spot: quietly, or with the reason on its session.
        guard let session = recording, session.takeID == take else { throw IntentActionError.cancelled }
        if case .failed(let message) = session.state { throw IntentActionError.failed(message) }
        guard streamingConsumer != nil || fileTranscribeTask != nil || stopHeldForStartup else {
            throw IntentActionError.notRecording
        }
        return try await awaitRecordingOutcome(of: take)
    }

    func awaitRecordingOutcome(of takeID: Int? = nil) async throws -> String {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                recordingOutcomeWaiters.append(RecordingOutcomeWaiter(id: id, takeID: takeID, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.dropRecordingOutcomeWaiter(id) }
        }
    }

    private func dropRecordingOutcomeWaiter(_ id: UUID) {
        guard let index = recordingOutcomeWaiters.firstIndex(where: { $0.id == id }) else { return }
        recordingOutcomeWaiters.remove(at: index).continuation.resume(throwing: IntentActionError.cancelled)
    }

    /// Answers the intents waiting on `takeID`'s take, and no other take's.
    func resolveRecordingOutcome(_ result: Result<String, any Error>, take takeID: Int?) {
        let due = recordingOutcomeWaiters.filter { $0.takeID == takeID }
        guard !due.isEmpty else { return }
        recordingOutcomeWaiters.removeAll { $0.takeID == takeID }
        for waiter in due { waiter.continuation.resume(with: result) }
    }

    /// A reset or a quit answers every intent still waiting, whatever take it waits on.
    func resolveEveryRecordingOutcome(_ result: Result<String, any Error>) {
        let due = recordingOutcomeWaiters
        recordingOutcomeWaiters = []
        for waiter in due { waiter.continuation.resume(with: result) }
    }
}
