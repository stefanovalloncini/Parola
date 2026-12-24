import Foundation
import os
import ParolaCore

enum LivePassState: Equatable, Sendable {
    case waiting
    case running(Double?)
    /// After the decode: the windows its closing lines came from, decoded once more.
    case checkingSignOffs(Double?)
    /// After the decode: Whisper hearing the take for turns in another language.
    case checkingLanguages(Double?)
    case failed
}

/// A take's full transcription, waiting to replace the live transcript its entry landed with.
struct LivePass: Sendable {
    let entryID: LibraryEntry.ID
    var options: TranscriptionOptions
    var snapshot: EntryEdits
    var live: Transcript
    var source: EntrySource
    var category: EntryCategory
    var title: String
    var takeID: Int?
    var audioDuration: TimeInterval?
    var naming = LiveSpeakerNaming()
    /// The checkpoint the next launch finishes it from.
    var recovery: Int?
    /// It has had a turn in this launch, which its checkpoint counts.
    var hasStarted = false
}

private struct LivePassNeedsAudio: Error {}

extension AppModel {

    /// The live transcript becomes the entry now; the full pass follows in the background and replaces it unless the user edited first.
    func landLiveTake(
        _ live: LiveMeetingTake, segments: [TranscriptSegment], url: URL, engineInput: URL?, title: String, source: EntrySource,
        category: EntryCategory, recovery: Int?, take: Int?, annotations: TakeAnnotations, options: TranscriptionOptions
    ) async {
        liveRecordingAudioURL = nil
        let finished = await StreamingTranscriptionSession.finishedTake(
            segments: segments, options: options, modelName: live.model, audioURL: url, engine: live.engine
        )
        let naming = await settleLiveSpeakerNames(of: live, guests: annotations.speakerCandidates)
        let processed = await postProcessDetached(finished).renamingSpeakers(naming.renames)
        releaseLiveMeeting(live)
        discardMeetingScratch([engineInput])
        let named = annotations.typedTitle ?? title
        let inPlace = opensAsItLands(take)
        if inPlace {
            recordedTake = RecordedTake(file: url, title: named, takeID: take, startsLivePass: true)
            clearDerivedArtifacts()
            selectedEntryID = nil
            restorePlaybackSource(url)
            transcript = processed
            adoptLoadedMediaDuration()
            readyForLandedTake()
            if route == .recording { showLandedTake() }
        }
        let saving = saveTake(
            processed, audio: url, title: title, source: source, category: category,
            landingAs: inPlace ? .liveTake : .backgroundLiveTake, recovery: recovery, take: take, annotations: annotations
        ) { [weak self] entry in
            self?.peopleController.assignSpeakers(naming.assignment, in: entry.id)
            self?.scheduleLivePass(
                for: entry,
                pass: LivePass(
                    entryID: entry.id, options: options, snapshot: EntryEdits(), live: processed, source: source,
                    category: category, title: LibraryEntryDisplay.title(for: entry), takeID: take,
                    audioDuration: processed.durationSeconds, naming: naming
                )
            )
        }
        Task { @MainActor [weak self] in
            guard (try? await saving.value) == nil else { return }
            self?.recordedTake?.startsLivePass = false
            self?.resolveRecordingOutcome(.failure(IntentActionError.failed(Self.transcriptionFailureMessage(for: LivePassEditedEntry()))), take: take)
        }
    }

    /// Once the landing's save and Me assignment are in: what the entry holds is the snapshot an edit is measured against.
    /// Take work, so a quit waits until the next launch can finish the pass.
    func scheduleLivePass(for entry: LibraryEntry, pass: LivePass) {
        trackTakeWork { [weak self] in
            guard let self else { return }
            defer { recordedTake?.startsLivePass = false }
            var pass = pass
            await peopleController.awaitSpeakerAssignmentWrites()
            let unfolded = micTrackRecords[entry.id] != nil
            guard !unfolded, let edits = try? await library.edits(of: entry.id) else {
                finishLiveLanding(of: pass, entry: entry, using: pass.live)
                return
            }
            pass.snapshot = edits
            _ = try? await library.stampLiveText(of: entry.id, landed: edits)
            pass.recovery = keepLivePass(pass)
            livePassQueue.insert(pass, at: 0)
            livePassStates[entry.id] = .waiting
            pumpLivePasses()
            await pendingRecoveryWrite?.value
        }
    }

    /// Launches that may start the same pass and end without a quit; one that brings Parola down each time then waits for the person.
    static let livePassLaunchLimit = 5

    /// The passes a quit or a crash cut off, back in line in the order their takes were made. Asked for at launch, and after each scan of the models for one whose model was away or still coming.
    func resumeLivePasses() {
        let owed = recoveryCheckpoints.filter { $0.value.kind == .livePass }.sorted { $0.value.startedAt < $1.value.startedAt }.map(\.key)
        guard !owed.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if !libraryLoaded { await refreshLibraryAndWait() }
            await awaitModelListRefresh()
            for recovery in owed { await resumeLivePass(recovery) }
        }
    }

    /// The pass goes on only over live text nobody changed. Where it can't, the live text stays, and the take gets its steps now.
    private func resumeLivePass(_ recovery: Int) async {
        guard let checkpoint = recoveryCheckpoints[recovery], let entryID = checkpoint.entryID, !entryAudioIsBusy(entryID) else { return }
        let loaded: LoadedEntry
        do {
            loaded = try await library.load(entryID)
        } catch is LibraryStore.LibraryError {
            return endRecovery(recovery)
        } catch {
            return
        }
        let entry = loaded.entry
        // Full words Transcribe Again didn't make are the pass's own: a crash cut its landing off, and the take still gets its steps.
        guard entry.deletedAt == nil, entry.holdsLiveText || entry.manifest.transcribedAt == nil else { return endRecovery(recovery) }
        let untouched = (try? await library.untouchedLiveText(of: entryID)) ?? nil
        let keptAudio = await library.keptAudio()
        // Nothing suspends from here on, so a quit, a run on the entry or another round of this that came first is seen.
        guard !quitPending, recoveryCheckpoints[recovery] != nil, !entryAudioIsBusy(entryID) else { return }
        let asked = checkpoint.options ?? makeOptions(
            task: .transcribe, model: checkpoint.modelName, language: checkpoint.language, source: entry.manifest.source
        )
        var pass = LivePass(
            entryID: entryID, options: asked, snapshot: untouched ?? EntryEdits(loaded.document), live: loaded.document.transcript,
            source: entry.manifest.source, category: entry.category, title: LibraryEntryDisplay.title(for: entry), takeID: nil,
            audioDuration: loaded.document.transcript.durationSeconds, naming: checkpoint.liveNaming ?? LiveSpeakerNaming(),
            recovery: recovery
        )
        let mayRun = untouched != nil && loaded.document.audioURL != nil && (checkpoint.launches ?? 0) < Self.livePassLaunchLimit
        switch mayRun ? livePassStart(asked, spoken: loaded.document.transcript.language) : .never {
        case .later:
            return
        case .never:
            finishLiveLanding(of: pass, entry: entry, using: pass.live)
        case .now(let options):
            pass.options = options
            // The take's landing ends only now, so Keep only the transcript applies, unless its audio was kept by hand since.
            if let keptAudio, !keptAudio.contains(entryID) { audioRemoval.entryLanded(entryID) }
            ParolaLog.notice(.appRecovery, "a take's full transcription goes on from the last launch")
            livePassQueue.append(pass)
            livePassStates[entryID] = .waiting
            pumpLivePasses()
        }
    }

    private enum LivePassStart {
        case now(TranscriptionOptions)
        /// Its model is away, broken or still on its way.
        case later
        case never
    }

    /// The run as the take's Stop set it up. With its model gone for good, the selected one steps in where it takes the language.
    private func livePassStart(_ asked: TranscriptionOptions, spoken: String) -> LivePassStart {
        if let model = asked.model {
            if isModelInstalled(model) { return .now(asked) }
            if modelDownload.mayComeBack(model) { return .later }
        }
        let standIn = settings.selectedModel
        let caps = ModelCatalog.staticCapabilities(forID: standIn) ?? .whisperKitDefaults
        let languages = LanguageChoices.scope(
            caps.supportedLanguages, engine: LanguageChoices.engine(of: standIn), appleSpeech: appleSpeechLanguageCodes
        )
        guard languages.allows(asked.language ?? spoken) else { return .never }
        guard isModelInstalled(standIn) else { return modelDownload.mayComeBack(standIn) ? .later : .never }
        var options = asked
        options.model = standIn
        if !caps.supportsTranslate { options.task = .transcribe }
        options.diarize = asked.diarize && caps.supportsDiarization
        return .now(options)
    }

    /// The landing steps and the Stop Recording intent's answer, on the transcript the entry ends up with.
    private func finishLiveLanding(of pass: LivePass, entry: LibraryEntry, using transcript: Transcript) {
        if let recovery = pass.recovery { endRecovery(recovery) }
        runLandingSteps(
            for: entry,
            landing: RunLanding(
                kind: .livePass, transcript: transcript, audioSource: nil, source: pass.source, category: pass.category,
                title: pass.title
            )
        )
        resolveRecordingOutcome(.success(transcript.text), take: pass.takeID)
    }

    func pumpLivePasses() {
        guard !quitPending, livePassTask == nil, takesAfterRecording.running == nil, !foregroundIsHeld, !livePassQueue.isEmpty else { return }
        var next = livePassQueue.removeFirst()
        if !next.hasStarted, let recovery = next.recovery { changeRecoveryCheckpoint(recovery) { $0.launches = ($0.launches ?? 0) + 1 } }
        next.hasStarted = true
        runningLivePass = next
        livePassRun &+= 1
        let run = livePassRun
        livePassStates[next.entryID] = .running(nil)
        livePassTask = Task { @MainActor [weak self, next] in
            await self?.runLivePass(next, run: run)
        }
    }

    /// Something the user started needs the session: the running pass steps back to the head of the line.
    func preemptLivePass() {
        guard let running = runningLivePass else { return }
        livePassTask?.cancel()
        livePassTask = nil
        runningLivePass = nil
        livePassQueue.insert(running, at: 0)
        livePassStates[running.entryID] = .waiting
    }

    /// The Stop button, Transcribe Again or a delete: the live transcript stays, and its entry gets the steps now.
    func dropLivePass(for entryID: LibraryEntry.ID, runningSteps: Bool = true) {
        var dropped: LivePass?
        if runningLivePass?.entryID == entryID {
            dropped = runningLivePass
            livePassTask?.cancel()
            livePassTask = nil
            runningLivePass = nil
        } else if let index = livePassQueue.firstIndex(where: { $0.entryID == entryID }) {
            dropped = livePassQueue.remove(at: index)
        }
        livePassStates[entryID] = nil
        if let recovery = dropped?.recovery { endRecovery(recovery) }
        if runningSteps, let dropped, let entry = libraryEntry(id: entryID) { finishLiveLanding(of: dropped, entry: entry, using: dropped.live) }
        pumpLivePasses()
        pumpWatchedLane()
    }

    /// A quit: each pass's checkpoint stays, for the next launch to go on from, and no longer counts this one.
    func dropAllLivePasses() {
        for pass in livePassQueue + [runningLivePass].compactMap(\.self) where pass.hasStarted {
            guard let recovery = pass.recovery else { continue }
            changeRecoveryCheckpoint(recovery) { $0.launches = $0.launches.map { max(0, $0 - 1) } }
        }
        livePassTask?.cancel()
        livePassTask = nil
        runningLivePass = nil
        livePassQueue = []
        livePassStates = [:]
    }

    /// A take that holds the passes back answers its Stop Recording intent with the live text it has.
    func resolveWaitingLiveStopIntents() {
        for index in livePassQueue.indices {
            guard let take = livePassQueue[index].takeID else { continue }
            livePassQueue[index].takeID = nil
            resolveRecordingOutcome(.success(livePassQueue[index].live.text), take: take)
        }
    }

    private func runLivePass(_ pass: LivePass, run: Int) async {
        // The launch is counted on disk before anything that could bring Parola down.
        await pendingRecoveryWrite?.value
        var engineFile: URL?
        defer { discardMeetingScratch([engineFile]) }
        do {
            let loaded = try await library.load(pass.entryID)
            guard let audio = loaded.document.audioURL else { throw LivePassNeedsAudio() }
            let handlers = makeLivePassHandlers(for: pass.entryID, duration: pass.audioDuration, run: run)
            let result = try await transcribeTakeAudio(
                url: audio, engineFile: &engineFile, source: pass.source, options: pass.options, handlers: handlers
            )
            try Task.checkCancellation()
            guard livePassRun == run, runningLivePass?.entryID == pass.entryID else { return }
            await swapInLivePass(result, for: pass)
        } catch {
            guard livePassRun == run, runningLivePass?.entryID == pass.entryID, !Task.isCancelled else { return }
            ParolaLog.error(.library, "a take's full transcription failed", [.error: .error(error)])
            livePassStates[pass.entryID] = .failed
            endLivePassRun()
            if let entry = libraryEntry(id: pass.entryID) { finishLiveLanding(of: pass, entry: entry, using: pass.live) }
        }
    }

    /// The engine calls these in order, so a reading taken after the check began is the check's own.
    func makeLivePassHandlers(for entryID: LibraryEntry.ID, duration: TimeInterval?, run: Int) -> TranscribeHandlers {
        let checking = OSAllocatedUnfairLock<TranscribeStage?>(initialState: nil)
        return TranscribeHandlers(
            onProgress: { [weak self] seconds in
                guard let duration, duration > 0 else { return }
                let inCheck = checking.withLock { $0 }
                Task { @MainActor in self?.noteLivePassProgress(min(1, seconds / duration), checking: inCheck, of: entryID, run: run) }
            },
            onStage: { [weak self] stage in
                guard stage == .checkingSignOffs || stage == .checkingLanguages else { return }
                checking.withLock { $0 = stage }
                Task { @MainActor in self?.noteLivePassProgress(nil, checking: stage, of: entryID, run: run) }
            }
        )
    }

    /// Each stage's fraction only climbs; a check counts from zero again, under its own words.
    private func noteLivePassProgress(_ fraction: Double?, checking: TranscribeStage?, of entryID: LibraryEntry.ID, run: Int) {
        guard livePassRun == run, let state = livePassStates[entryID] else { return }
        func climbed(_ shown: Double?) -> Double? {
            guard let fraction else { return shown }
            return max(shown ?? 0, fraction)
        }
        let next: LivePassState
        switch (state, checking) {
        case (.running(let shown), nil): next = .running(climbed(shown))
        case (.running, .checkingSignOffs): next = .checkingSignOffs(fraction)
        case (.running, .checkingLanguages), (.checkingSignOffs, .checkingLanguages): next = .checkingLanguages(fraction)
        case (.checkingSignOffs(let shown), .checkingSignOffs): next = .checkingSignOffs(climbed(shown))
        case (.checkingLanguages(let shown), .checkingLanguages): next = .checkingLanguages(climbed(shown))
        default: return
        }
        if next != state { livePassStates[entryID] = next }
    }

    private func endLivePassRun() {
        if let recovery = runningLivePass?.recovery { endRecovery(recovery) }
        runningLivePass = nil
        livePassTask = nil
        pumpLivePasses()
        pumpWatchedLane()
    }

    /// On the main actor, in the turn that swaps the result in: whatever the user did to the entry since the live landing wins.
    private func swapInLivePass(_ result: Transcript, for pass: LivePass) async {
        guard let entry = libraryEntry(id: pass.entryID) else {
            livePassStates[pass.entryID] = nil
            endLivePassRun()
            return
        }
        let current: EntryEdits?
        if selectedEntryID == pass.entryID { isEditingTranscriptText = false }
        if selectedEntryID == pass.entryID, let open = transcript {
            current = EntryEdits(
                segments: open.segments, favorites: selectedEntryFavorites,
                notes: Dictionary(uniqueKeysWithValues: segmentNotesByID.map { (String($0.key), $0.value) }),
                speakerAssignments: selectedEntrySpeakerAssignments, isTranslated: !open.translations.isEmpty
            )
        } else {
            current = try? await library.edits(of: pass.entryID)
        }
        guard current == pass.snapshot else {
            keepLiveTranscript(of: pass, entry: entry, translated: current?.isTranslated == true)
            return
        }
        let carried = carryLiveSpeakerNames(onto: result, from: pass)
        var landing = RunLanding.livePass(of: pass.entryID, transcript: carried.transcript, expecting: pass.snapshot)
        landing.source = pass.source
        landing.assigning = carried.assignment
        landing.mayRemoveAudio = pass.options.task == .transcribe
        let saving = land(landing)
        do {
            let landed = try await saving.value
            livePassStates[pass.entryID] = nil
            if selectedEntryID == landed.id {
                exportNotice = ExportNotice(
                    message: String(localized: "Updated with the full transcription"), failures: [], folder: nil, tone: .info
                )
            }
            noteUnplacedLiveNames(carried.unplaced)
            resolveRecordingOutcome(.success(result.text), take: pass.takeID)
            endLivePassRun()
        } catch is LivePassEditedEntry {
            keepLiveTranscript(of: pass, entry: entry)
        } catch {
            livePassStates[pass.entryID] = .failed
            endLivePassRun()
            finishLiveLanding(of: pass, entry: entry, using: pass.live)
        }
    }

    private func keepLiveTranscript(of pass: LivePass, entry: LibraryEntry, translated: Bool = false) {
        livePassStates[pass.entryID] = nil
        exportNotice = ExportNotice(
            message: translated
                ? String(localized: "Kept the live text with its translation. Transcribe Again runs the full transcription.")
                : String(localized: "Kept your edits. Transcribe Again runs the full transcription."),
            failures: [], folder: nil, tone: .info
        )
        endLivePassRun()
        finishLiveLanding(of: pass, entry: entry, using: pass.live)
    }

    /// The steps a transcription of a take's audio runs, shared by a take's own run and its background pass: the meeting's sides, the engine's mono mix, the post-process.
    func transcribeTakeAudio(
        url: URL, engineFile: inout URL?, source: EntrySource, options: TranscriptionOptions, handlers: TranscribeHandlers
    ) async throws -> Transcript {
        var meeting = engineFile != nil
        if !meeting { meeting = await isMeetingStereo(url, source: source) }
        if meeting, engineFile == nil { engineFile = try await meetingEngineFile(for: url, model: options.model) }
        modelResidency.sessionRunBegan()
        defer { modelResidency.sessionRunEnded() }
        let result = try await session.transcribe(
            source: FileAudioSource(url: engineFile ?? url),
            options: meeting ? meetingOptions(options, stereo: url) : options,
            partialHandler: handlers.onPartial,
            progressHandler: handlers.onProgress,
            stageHandler: handlers.onStage,
            preparingHandler: handlers.onPreparing,
            workProfileHandler: handlers.onWorkProfile
        )
        var processed = await postProcessDetached(result)
        if meeting { processed.sourceURL = url }
        return processed
    }
}
