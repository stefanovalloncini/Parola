import Foundation
import ParolaCore

/// The re-run in flight: which entry, and the model and language the engine was handed.
struct RetranscribeRequest: Equatable, Sendable {
    let entryID: LibraryEntry.ID
    let modelName: String
    /// nil is Auto, the same thing it means in the language picker.
    let language: String?
}

/// What Transcribe Again was asked to run with, kept while the re-run waits for its turn.
struct RerunChoices: Equatable, Sendable {
    let modelName: String
    /// nil is Auto, the same thing it means in the language picker.
    let language: String?
    var audioTrack: Int32?
    var service: UUID?
    var landing: RunLanding.Kind = .rerun
}

/// An entry waiting to run again: with its own choices, as Transcribe Again asked; without, in the queue, as a bulk re-run does.
struct DeferredRerun: Equatable, Sendable {
    let entryID: LibraryEntry.ID
    var choices: RerunChoices?
}

/// A re-run the user picked, waiting on the "Transcribe again?" alert.
struct RetranscribeAsk: Equatable, Sendable {
    let modelName: String
    let language: String?
    let choiceLabel: String
    /// Set when the run has to fall back off the entry's own model, so the alert can name it.
    let substituteModelLabel: String?
    /// The entry was made from one file per speaker, and the run will read their mix.
    var fromTracks = false
    /// The audio track the run reads, by its id in the file; nil reads what a player plays.
    var audioTrack: Int32?
    /// The online service the run sends the audio to in place of the model; nil runs on this Mac.
    var service: AIServiceConfig?
}

struct TranscribeAgainLanguagePick: Equatable, Sendable {
    let code: String
    let label: String
}

/// What the Not Transcribed page's menus picked for one entry; a nil field takes the selected model or language.
struct FirstTranscribePick: Equatable, Sendable {
    let entryID: LibraryEntry.ID
    var modelName: String?
    /// "" is Auto.
    var language: String?
}

extension AppModel {

    /// Imported subtitles and fetched captions carry no audio, so there is nothing to run again.
    var canRetranscribeSelectedEntry: Bool {
        guard let id = selectedEntryID, let entry = libraryEntry(id: id) else { return false }
        return entry.manifest.audioFilename != nil
    }

    /// A take saved as audio alone: no model has run on it, which isn't the same as finding no speech.
    var transcriptIsUntranscribed: Bool {
        guard let transcript else { return false }
        return transcript.modelName.isEmpty && transcript.segments.isEmpty
    }

    /// The take on screen couldn't be saved, so no page may say the library has it.
    var openTakeIsNotSaved: Bool {
        guard selectedEntryID == nil, let recordedTake, recordedTake.file == sourceFileURL else { return false }
        return recordedTake.notSaved
    }

    /// Transcribes the loaded entry's audio for the first time, with the selected model and language.
    func transcribeLoadedEntry() {
        retranscribeCurrentEntry(model: settings.selectedModel, language: settings.selectedLanguage)
    }

    /// The pick the Not Transcribed page holds for the open entry; one made on another entry is forgotten.
    private var openEntryPick: FirstTranscribePick? {
        guard let pick = firstTranscribePick, pick.entryID == selectedEntryID else { return nil }
        return pick
    }

    /// The model the Not Transcribed page's Transcribe will run.
    var firstTranscribeModel: String {
        openEntryPick?.modelName ?? settings.selectedModel
    }

    /// nil is Auto, the same thing it means in the language picker.
    var firstTranscribeLanguage: String? {
        guard let language = openEntryPick?.language else { return settings.selectedLanguage }
        return language.isEmpty ? nil : language
    }

    func pickFirstTranscribeModel(_ modelName: String) {
        guard let entryID = selectedEntryID else { return }
        var pick = openEntryPick ?? FirstTranscribePick(entryID: entryID)
        pick.modelName = modelName
        firstTranscribePick = pick
    }

    func pickFirstTranscribeLanguage(_ code: String?) {
        guard let entryID = selectedEntryID else { return }
        var pick = openEntryPick ?? FirstTranscribePick(entryID: entryID)
        pick.language = code ?? ""
        firstTranscribePick = pick
    }

    /// The Not Transcribed page's Transcribe: the model and language its menus show.
    func transcribeLoadedEntryWithPick() {
        retranscribeCurrentEntry(model: firstTranscribeModel, language: firstTranscribeLanguage)
        firstTranscribePick = nil
    }

    /// Why the inspector's two menus are shut, or nil when they are open for business.
    var retranscribeUnavailableReason: String? {
        guard selectedEntryID != nil, !canRetranscribeSelectedEntry else { return nil }
        if let deleted = selectedEntryAudioDeletedAt { return Self.audioDeletedNote(on: deleted) }
        return String(localized: "This transcript came in without its audio, so there is nothing to transcribe again.")
    }

    /// A transcribed entry with its audio and no re-run going: what Transcribe Again needs.
    var canTranscribeAgain: Bool {
        transcript != nil && !transcriptIsUntranscribed && canRetranscribeSelectedEntry && retranscribeRequest == nil
            && !selectedEntryIsSwapping
    }

    /// The models a re-run can use without a download.
    var transcribeAgainModels: [ModelVariant] {
        Self.selectableModels(availableModels)
            .filter(\.isInstalled)
            .compactMap { ModelCatalog.variant(id: $0.name) }
    }

    /// Auto and "no language recorded" are the same answer, and the menus offer it once.
    var transcriptLanguageCode: String? {
        let code = transcript?.language ?? ""
        return code.isEmpty ? nil : code
    }

    /// The model a re-run keeps: the entry's own, or the selected one when that one is gone.
    func transcribeAgainModel(among variants: [ModelVariant]) -> String {
        let current = transcript?.modelName ?? ""
        return variants.contains { $0.id == current } ? current : settings.selectedModel
    }

    /// What that model can transcribe, so the language menus can shut the codes it would refuse: the engine's own scope, as the intake picker reads it.
    func transcribeAgainLanguages(among variants: [ModelVariant], firstRun: Bool = false) -> ParolaCore.SupportedLanguages {
        let runs = firstRun ? firstTranscribeModel : transcribeAgainModel(among: variants)
        return LanguageChoices.scope(
            ModelCatalog.staticCapabilities(forID: runs)?.supportedLanguages ?? .all,
            engine: LanguageChoices.engine(of: runs),
            appleSpeech: appleSpeechLanguageCodes
        )
    }

    /// A pick in the Other Language sheet waits for the sheet to close before the alert asks about it: SwiftUI drops an alert raised while a sheet is still closing.
    func chooseTranscribeAgainLanguage(code: String, label: String) {
        pickedTranscribeAgainLanguage = TranscribeAgainLanguagePick(code: code, label: label)
        showingTranscribeAgainLanguages = false
    }

    func finishTranscribeAgainLanguageSheet() {
        let firstRun = languageSheetIsForFirstRun
        languageSheetIsForFirstRun = false
        guard let pick = pickedTranscribeAgainLanguage else { return }
        pickedTranscribeAgainLanguage = nil
        if firstRun {
            pickFirstTranscribeLanguage(pick.code)
        } else {
            askToTranscribeAgain(language: pick.code, label: pick.label)
        }
    }

    /// The online services Transcribe Again offers: only for an entry made from a file or a link, never a recording or a meeting.
    var transcribeAgainServices: [AIServiceConfig] {
        guard let id = selectedEntryID, let source = libraryEntry(id: id)?.manifest.source, source == .file || source == .web else { return [] }
        return transcriptionServices
    }

    /// The service the open transcript was last made through, while its audio may still go there; nil when it ran on this Mac.
    var transcribeAgainService: AIServiceConfig? {
        guard let made = transcript?.modelName, !made.isEmpty else { return nil }
        return transcribeAgainServices.first { $0.transcriptionService?.transcriptModelName == made }
    }

    /// What plain Transcribe Again says when it goes back to the service the transcript came from.
    var transcribeAgainTitle: String {
        transcribeAgainService.map { String(localized: "Transcribe Again with \($0.name)") } ?? String(localized: "Transcribe Again")
    }

    /// The Transcribe Again menu's first item, which names the service when it goes back to one.
    var transcribeAgainSameTitle: String {
        transcribeAgainService == nil ? String(localized: "Same Model and Language") : transcribeAgainTitle
    }

    /// The same model and language as before, or the same service while it can be used; the run still reads today's Settings, such as Detect speakers.
    func askToTranscribeAgain() {
        guard canTranscribeAgain else { return }
        let runs = transcribeAgainModel(among: transcribeAgainModels)
        let service = transcribeAgainService
        pendingRetranscribe = RetranscribeAsk(
            modelName: runs,
            language: transcriptLanguageCode,
            choiceLabel: service?.name ?? Self.modelLabel(runs),
            substituteModelLabel: service == nil ? substituteModelLabel(for: runs) : nil,
            fromTracks: selectedEntryIsConversation,
            audioTrack: transcript?.audioTrack,
            service: service
        )
    }

    /// Picking the service the transcript already came from asks nothing, as picking its model doesn't.
    func askToTranscribeAgain(service id: UUID) {
        guard canTranscribeAgain, let service = transcribeAgainServices.first(where: { $0.id == id }),
              service.id != transcribeAgainService?.id else { return }
        pendingRetranscribe = RetranscribeAsk(
            modelName: transcribeAgainModel(among: transcribeAgainModels),
            language: transcriptLanguageCode,
            choiceLabel: service.name,
            substituteModelLabel: nil,
            fromTracks: selectedEntryIsConversation,
            audioTrack: transcript?.audioTrack,
            service: service
        )
    }

    /// Picking the model the entry already carries asks nothing: the value menus are for changing it.
    func askToTranscribeAgain(model modelName: String, label: String) {
        guard modelName != transcript?.modelName else { return }
        pendingRetranscribe = RetranscribeAsk(
            modelName: modelName,
            language: transcriptLanguageCode,
            choiceLabel: label,
            substituteModelLabel: nil,
            fromTracks: selectedEntryIsConversation,
            audioTrack: transcript?.audioTrack
        )
    }

    func askToTranscribeAgain(language code: String?, label: String) {
        guard code != transcriptLanguageCode else { return }
        let runs = transcribeAgainModel(among: transcribeAgainModels)
        let service = transcribeAgainService
        pendingRetranscribe = RetranscribeAsk(
            modelName: runs,
            language: code,
            choiceLabel: label,
            substituteModelLabel: service == nil ? substituteModelLabel(for: runs) : nil,
            fromTracks: selectedEntryIsConversation,
            audioTrack: transcript?.audioTrack,
            service: service
        )
    }

    /// Picking the track the transcript already read asks nothing, as the other value menus do.
    func askToTranscribeAgain(audioTrack: Int32?, label: String) {
        guard canTranscribeAgain, audioTrack != transcript?.audioTrack else { return }
        let runs = transcribeAgainModel(among: transcribeAgainModels)
        let service = transcribeAgainService
        pendingRetranscribe = RetranscribeAsk(
            modelName: runs,
            language: transcriptLanguageCode,
            choiceLabel: label,
            substituteModelLabel: service == nil ? substituteModelLabel(for: runs) : nil,
            audioTrack: audioTrack,
            service: service
        )
    }

    /// The open entry's audio tracks when its file has more than one to pick from; empty otherwise.
    func audioTracksOfOpenEntry() async -> [AudioTrackInfo] {
        guard let url = sourceFileURL, canRetranscribeSelectedEntry, !selectedEntryIsConversation else { return [] }
        let tracks = await AudioTrackList.load(from: url, deadline: fileReadDeadline)
        return tracks.count > 1 ? tracks : []
    }

    /// "Track 2 · English", or "Track 2" when the file names no language for it.
    static func audioTrackLabel(_ track: AudioTrackInfo) -> String {
        guard let name = track.languageCode.flatMap({ LanguageDisplay.name(for: $0) }) else {
            return String(localized: "Track \(track.number)")
        }
        return String(localized: "Track \(track.number) · \(name)")
    }

    /// The track the open transcript read, or Auto when it read what a player plays.
    func audioTrackValue(among tracks: [AudioTrackInfo]) -> String {
        guard let id = transcript?.audioTrack, let track = tracks.first(where: { $0.id == id }) else {
            return String(localized: "Auto")
        }
        return Self.audioTrackLabel(track)
    }

    /// The open entry was made from one file per speaker, so a run reads their mix.
    var selectedEntryIsConversation: Bool {
        selectedEntryID.flatMap { libraryEntry(id: $0) }?.manifest.conversationSpeakers != nil
    }

    /// What a rerun's pane calls its run: the entry, where the audio file in its bundle is named "audio.wav".
    var rerunEntryTitle: String? {
        retranscribeRequest.flatMap { libraryEntry(id: $0.entryID)?.title }
    }

    /// Opens the entry being transcribed again, and its run over it.
    func showRerun(_ request: RetranscribeRequest) -> Task<Void, Never> {
        Task { [weak self] in
            guard let self, (try? await openEntry(request.entryID)) != nil, retranscribeRequest == request else { return }
            liveRun.isAside = false
            phase = liveRun.phase ?? .loadingModel(name: request.modelName)
            route = .transcript
            givePlaybackItsLines()
        }
    }

    func confirmTranscribeAgain() {
        guard let ask = pendingRetranscribe else { return }
        pendingRetranscribe = nil
        retranscribeCurrentEntry(model: ask.modelName, language: ask.language, audioTrack: ask.audioTrack, service: ask.service?.id)
    }

    private func substituteModelLabel(for runs: String) -> String? {
        runs == transcript?.modelName ? nil : Self.modelLabel(runs)
    }

    /// Runs the loaded entry's own audio again and replaces what the entry holds; the one entry point. A take's Retry, and the first run on a take saved without words, land as the take would have.
    /// With `service`, the audio goes to that online service; one that can no longer be used runs nothing rather than run elsewhere. While a file or a link runs, it waits for that to end.
    func retranscribeCurrentEntry(
        model modelName: String, language: String?, audioTrack: Int32? = nil, landingAs requested: RunLanding.Kind? = nil,
        service: UUID? = nil
    ) {
        guard let entryID = selectedEntryID, canRetranscribeSelectedEntry, retranscribeRequest == nil,
              !entryTrims.isBusy(entryID) else { return }
        if let service {
            guard transcribeAgainServices.contains(where: { $0.id == service }), cloudTarget(forService: service) != nil else { return }
        }
        let choices = RerunChoices(
            modelName: modelName, language: language, audioTrack: audioTrack, service: service,
            landing: requested ?? (transcriptIsUntranscribed ? .retriedTake : .rerun)
        )
        guard !takeIsRunning else {
            noteRunWaitsForTake()
            return
        }
        // A take still transcribing gives way, since its save keeps it. A file or a link would be lost, so the re-run waits.
        guard duplicateCheckTask == nil, !runOwnsPhase || batchTask != nil else {
            audioRemoval.keepAudio(of: entryID)
            deferRerun(DeferredRerun(entryID: entryID, choices: choices))
            noteArrivalWaitsForRun()
            return
        }
        startRerun(of: entryID, choices)
    }

    /// The last ask for an entry is the one that waits.
    func deferRerun(_ rerun: DeferredRerun) {
        deferredReruns.removeAll { $0.entryID == rerun.entryID }
        deferredReruns.append(rerun)
    }

    /// A waiting re-run goes with the choices it had, whatever is open by now, or waits on while something else runs.
    func runDeferredRerun(_ rerun: DeferredRerun) {
        guard let choices = rerun.choices, let entry = libraryEntry(id: rerun.entryID), Self.hasStoredAudio(entry),
              !entryTrims.isBusy(entry.id) else { return }
        guard !foregroundIsHeld, retranscribeRequest == nil else {
            deferRerun(rerun)
            return
        }
        startRerun(of: entry.id, choices)
    }

    private func startRerun(of entryID: LibraryEntry.ID, _ choices: RerunChoices) {
        let cloud = cloudTarget(forService: choices.service)
        guard choices.service == nil || cloud != nil, let entry = libraryEntry(id: entryID) else { return }
        audioRemoval.keepAudio(of: entryID)
        // Always transcribe: translating to English would ignore the language the menu just picked.
        var options = makeOptions(
            task: .transcribe, model: choices.modelName, language: choices.language, source: entry.manifest.source, cloud: cloud
        )
        options.audioTrack = choices.audioTrack
        retranscribeRequest = RetranscribeRequest(
            entryID: entryID, modelName: cloud?.service.transcriptModelName ?? choices.modelName, language: options.language
        )
        dropLivePass(for: entryID, runningSteps: false)
        dropTakeAfterRecording(entryID)
        let runToken = nextFileRunToken()
        stopTakeRunForNewWork()
        cancelAndTrack(&fileTranscribeTask)
        fileTranscribeTask = Task { [weak self] in
            await self?.runRetranscription(entryID: entryID, choices: choices, options: options, runToken: runToken)
        }
        let title = LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles)
        noteRequeue(.rerun(DeferredRerun(entryID: entryID, choices: choices), title: title), for: fileTranscribeTask)
    }

    private func runRetranscription(
        entryID: LibraryEntry.ID,
        choices: RerunChoices,
        options: TranscriptionOptions,
        runToken: Int
    ) async {
        let modelName = choices.modelName
        var landing: Task<LibraryEntry, any Error>?
        var engineFile: URL?
        var showsRun = false
        defer { discardMeetingScratch([engineFile]) }
        do {
            let loaded = try await library.load(entryID)
            guard let audioURL = loaded.document.audioURL else {
                throw ParolaError.ioError(
                    loaded.entry.audioDeletedAt.map { Self.audioDeletedNote(on: $0) }
                        ?? String(localized: "This transcript came in without its audio.")
                )
            }
            clearLiveText()
            fileTranscribeFraction = nil
            fileTranscribeStage = nil
            // One that waited can start with another entry open, whose page it leaves alone.
            showsRun = selectedEntryID == entryID
            if showsRun {
                phase = options.cloud != nil ? .transcribing(file: audioURL)
                    : ModelStore.shared.isInstalled(modelName) ? .loadingModel(name: modelName)
                    : .downloadingModel(name: modelName, progress: 0)
            }
            let meeting = await isMeetingStereo(audioURL, source: loaded.entry.manifest.source)
            if meeting { engineFile = try await meetingEngineFile(for: audioURL, model: modelName) }
            modelResidency.sessionRunBegan()
            defer { modelResidency.sessionRunEnded() }
            let result = try await session.transcribe(
                source: FileAudioSource(url: engineFile ?? audioURL),
                options: meeting ? meetingOptions(options, stereo: audioURL) : options,
                downloadProgress: makeDownloadProgressHandler(for: modelName),
                partialHandler: makeFilePartialHandler(runToken: runToken),
                progressHandler: makeFileProgressHandler(runToken: runToken),
                stageHandler: makeFileStageHandler(fileURL: audioURL, runToken: runToken),
                preparingHandler: makeFilePreparingHandler(runToken: runToken),
                workProfileHandler: makeFileWorkProfileHandler(runToken: runToken),
                linesHandler: makeFileLinesHandler(runToken: runToken)
            )
            var processed = await postProcessDetached(result)
            if meeting { processed.sourceURL = audioURL }
            // The engine stamps the bundle file it read; a link's entry keeps pointing at its page.
            if let page = loaded.document.transcript.sourceURL, !page.isFileURL { processed.sourceURL = page }
            // Post-processing is a suspension a cancel can land in, and past this line the old
            // transcript is gone: check rather than overwrite a take the user stopped.
            try Task.checkCancellation()
            var rerun = RunLanding.rerun(of: loaded, transcript: processed, library: library.libraryURL)
            if choices.landing == .retriedTake { rerun = .retriedTake(of: loaded, transcript: processed, audio: audioURL) }
            rerun.noteTranscribedAgain(options.task == .transcribe)
            landing = land(rerun)
            dropRequeue(of: fileTranscribeTask)
        } catch {
            if fileRunGeneration == runToken { noteRetranscriptionFailure(error, of: DeferredRerun(entryID: entryID, choices: choices)) }
        }
        if let landing {
            let saved = try? await landing.value
            // A save that failed leaves nothing else to move the phase off the run.
            if showsRun, fileRunGeneration == runToken, phase.isRun { phase = saved != nil && transcript != nil ? .ready : .idle }
            if let saved, selectedEntryID != entryID { arrivalNotice = ArrivalNotice(landed: saved, origin: .run) }
        }
        retranscribeRequest = nil
        guard fileRunGeneration == runToken else {
            // A re-run waiting its turn waits for this one to unwind too.
            foregroundLetGo()
            return
        }
        // Its stage events can have taken the phase of a model download that ran beside it.
        if !showsRun { leaveRunPhase() }
        clearLiveText()
        fileTranscribeFraction = nil
        fileTranscribeStage = nil
        fileTranscribeTask = nil
        retireFileRun(runToken)
    }

    /// The entry on screen is whole after a failed run, so it stays open with a notice; a broken model keeps the error card's Download Again.
    /// A run whose entry isn't open leaves the page alone, and its notice names the entry; one deleted meanwhile has nothing to say.
    private func noteRetranscriptionFailure(_ error: any Error, of rerun: DeferredRerun) {
        let entryID = rerun.entryID
        let cancelled = error is CancellationError || Task.isCancelled
        guard cancelled || selectedEntryID == entryID else {
            leaveRunPhase()
            guard let entry = libraryEntry(id: entryID) else { return }
            let title = LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles)
            reportRunFailure(error, name: title, retry: .rerun(rerun, title: title), keepsEarlierTranscript: !entry.modelName.isEmpty)
            return
        }
        guard !cancelled, transcript != nil, Self.modelThatFailedToLoad(error) == nil, libraryEntry(id: entryID) != nil else {
            applyTranscriptionError(error)
            return
        }
        phase = .ready
        reportRunFailure(error, name: transcriptHeaderTitle, retry: nil, keepsEarlierTranscript: true)
    }

    nonisolated static func keptTranscriptDetail(for error: any Error, bundle: Bundle = .main) -> String {
        let kept = String(localized: "The earlier transcript was kept.", bundle: bundle)
        let why = (error as? CloudTranscriptionError).map { cloudFailureWithoutVerdict($0, bundle: bundle) }
            ?? errorDetail(from: transcriptionFailureMessage(for: error, bundle: bundle), bundle: bundle)
        return kept + " " + why
    }

    private nonisolated static func cloudFailureWithoutVerdict(_ error: CloudTranscriptionError, bundle: Bundle) -> String {
        switch error {
        case .rejected(let service, let part, let count, let status, let message):
            let line = count > 1
                ? String(localized: "\(service) couldn't transcribe part \(part) of \(count) (HTTP \(status)).", bundle: bundle)
                : String(localized: "\(service) couldn't transcribe the audio (HTTP \(status)).", bundle: bundle)
            return [line, message].compactMap { $0 }.joined(separator: " ")
        case .unreachable(let service, let part, let count) where count > 1:
            return String(localized: "\(service) couldn't be reached while sending part \(part) of \(count).", bundle: bundle)
        case .unreachable(let service, _, _):
            return String(localized: "\(service) couldn't be reached.", bundle: bundle)
        case .timedOut(let service):
            return String(localized: "\(service) took too long to answer.", bundle: bundle)
        case .unreadableAnswer(let service, let part, let count) where count > 1:
            return String(localized: "\(service) answered part \(part) of \(count) in a way Parola can't read.", bundle: bundle)
        case .unreadableAnswer(let service, _, _):
            return String(localized: "\(service) answered in a way Parola can't read.", bundle: bundle)
        case .partTooLarge(let service):
            return String(localized: "Part of the audio came out larger than \(service) accepts.", bundle: bundle)
        case .redirected(let service, let from, let to):
            return String(localized: "\(service) answered with a redirect from \(from) to \(to). Parola won't send audio to a host you didn't choose.", bundle: bundle)
        case .missingKey, .refusedKey:
            return FailureText.message(for: error, bundle: bundle)
        }
    }
}
