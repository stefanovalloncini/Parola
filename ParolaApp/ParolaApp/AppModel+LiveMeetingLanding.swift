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

/// A take's full transcription, waiting in memory to replace the live transcript its entry landed with.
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
        let inPlace = take.map { stageShows($0) } ?? true
        if inPlace {
            recordedTake = RecordedTake(file: url, title: named, takeID: take)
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
            self?.resolveRecordingOutcome(.failure(IntentActionError.failed(Self.transcriptionFailureMessage(for: LivePassEditedEntry()))), take: take)
        }
    }

    /// Once the landing's save and Me assignment are in: what the entry holds is the snapshot an edit is measured against.
    func scheduleLivePass(for entry: LibraryEntry, pass: LivePass) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            var pass = pass
            await peopleController.awaitSpeakerAssignmentWrites()
            let unfolded = micTrackRecords[entry.id] != nil
            guard !unfolded, let edits = try? await library.edits(of: entry.id) else {
                finishLiveLanding(of: pass, entry: entry, using: pass.live)
                return
            }
            pass.snapshot = edits
            livePassQueue.insert(pass, at: 0)
            livePassStates[entry.id] = .waiting
            pumpLivePasses()
        }
    }

    /// The landing steps and the Stop Recording intent's answer, on the transcript the entry ends up with.
    private func finishLiveLanding(of pass: LivePass, entry: LibraryEntry, using transcript: Transcript) {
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
        guard livePassTask == nil, takesAfterRecording.running == nil, !foregroundIsHeld, let next = livePassQueue.first else { return }
        livePassQueue.removeFirst()
        runningLivePass = next
        livePassRun &+= 1
        let run = livePassRun
        livePassStates[next.entryID] = .running(nil)
        livePassTask = Task { @MainActor [weak self] in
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

    /// The Stop button, Transcribe Again, a delete or a quit: the live transcript stays, and its entry gets the steps now.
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
        if runningSteps, let dropped, let entry = libraryEntry(id: entryID) { finishLiveLanding(of: dropped, entry: entry, using: dropped.live) }
        pumpLivePasses()
        pumpWatchedLane()
    }

    func dropAllLivePasses() {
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
        if selectedEntryID == pass.entryID, let open = transcript {
            current = EntryEdits(
                segments: open.segments, favorites: selectedEntryFavorites,
                notes: Dictionary(uniqueKeysWithValues: segmentNotesByID.map { (String($0.key), $0.value) }),
                speakerAssignments: selectedEntrySpeakerAssignments
            )
        } else {
            current = try? await library.edits(of: pass.entryID)
        }
        guard current == pass.snapshot else {
            keepLiveTranscript(of: pass, entry: entry)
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

    private func keepLiveTranscript(of pass: LivePass, entry: LibraryEntry) {
        livePassStates[pass.entryID] = nil
        exportNotice = ExportNotice(
            message: String(localized: "Kept your edits. Transcribe Again runs the full transcription."),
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
