import Foundation
import ParolaCore

/// Takes a new recording stopped while they transcribed: saved without words, they wait in the order they were stopped and run one at a time once nothing records.
struct TakesAfterRecording {
    enum State: Equatable {
        case waiting
        case transcribing
    }

    private(set) var waiting: [LibraryEntry.ID] = []
    private(set) var running: LibraryEntry.ID?
    /// Moves with every start, so a run that was stopped or replaced since lands nothing.
    private(set) var generation = 0
    fileprivate var task: Task<Void, Never>?
    /// The take run a recording's start stopped: its save waits here rather than for Transcribe.
    var runStoppedByRecording: Int?

    var isEmpty: Bool { waiting.isEmpty && running == nil }

    func state(of id: LibraryEntry.ID) -> State? {
        if running == id { return .transcribing }
        return waiting.contains(id) ? .waiting : nil
    }

    func isRunning(_ id: LibraryEntry.ID, generation: Int) -> Bool {
        running == id && self.generation == generation
    }

    mutating func add(_ id: LibraryEntry.ID) {
        guard state(of: id) == nil else { return }
        waiting.append(id)
    }

    /// The first waiting take, which runs from now.
    mutating func startNext() -> LibraryEntry.ID? {
        guard running == nil, !waiting.isEmpty else { return nil }
        generation &+= 1
        running = waiting.removeFirst()
        return running
    }

    /// The running take goes back to the head of the line.
    mutating func stepBack() {
        guard let id = running else { return }
        stopRun()
        waiting.insert(id, at: 0)
    }

    mutating func remove(_ id: LibraryEntry.ID) {
        if running == id { stopRun() }
        waiting.removeAll { $0 == id }
    }

    mutating func removeAll() {
        stopRun()
        waiting = []
    }

    /// The run let go of its take, which waits no more.
    mutating func finish(_ id: LibraryEntry.ID, generation: Int) {
        guard isRunning(id, generation: generation) else { return }
        running = nil
        task = nil
    }

    private mutating func stopRun() {
        task?.cancel()
        task = nil
        running = nil
    }
}

extension RunLanding {
    /// A take saved without words, transcribed now: it replaces its entry, its title loses the note, and it is delivered as the take would have been.
    static func retriedTake(of loaded: LoadedEntry, transcript: Transcript, audio: URL) -> RunLanding {
        RunLanding(
            kind: .retriedTake,
            transcript: transcript,
            audioSource: audio,
            source: loaded.entry.manifest.source,
            category: loaded.entry.category,
            title: AppModel.transcribedTitle(from: loaded.entry.title) ?? loaded.entry.title,
            rerunEntryID: loaded.entry.id
        )
    }
}

extension AppModel {

    /// A take a recording stopped mid-run, now in the library: it waits for the recording, and the notice says so.
    func transcribeAfterRecording(_ entry: LibraryEntry) {
        takesAfterRecording.add(entry.id)
        exportNotice = ExportNotice(
            message: String(localized: "Saved the previous recording. Parola transcribes it after this one."),
            failures: [], folder: nil, tone: .info,
            actions: [ExportNotice.Action(title: String(localized: "Open"), handler: .openEntry(entry.id))]
        )
        pumpTakesAfterRecording()
    }

    /// No take records or transcribes, no other run or pass has the session, and Live Captions and calls are off.
    var takesAfterRecordingMayRun: Bool {
        !quitPending && !foregroundIsHeld && liveCaptions?.isActive != true && !callYield.current.callActive
            && livePassTask == nil && livePassQueue.isEmpty && watchedLaneTask == nil
    }

    func pumpTakesAfterRecording() {
        guard takesAfterRecording.running == nil, !takesAfterRecording.waiting.isEmpty, takesAfterRecordingMayRun else { return }
        for id in takesAfterRecording.waiting where !takeStillWaits(id) {
            takesAfterRecording.remove(id)
        }
        guard let id = takesAfterRecording.startNext() else {
            pumpWatchedLane()
            return
        }
        let generation = takesAfterRecording.generation
        takesAfterRecording.task = Task { [weak self] in
            await self?.runTakeAfterRecording(id, generation: generation)
        }
    }

    /// Something else needs the session: the running take steps back to the head of the line, its audio untouched.
    func preemptTakeAfterRecording() {
        guard takesAfterRecording.running != nil else { return }
        takesAfterRecording.stepBack()
    }

    /// Transcribe was pressed on it, or it left the library: it waits no more, and the next one may go.
    func dropTakeAfterRecording(_ id: LibraryEntry.ID) {
        guard takesAfterRecording.state(of: id) != nil else { return }
        takesAfterRecording.remove(id)
        Task { [weak self] in self?.pumpTakesAfterRecording() }
    }

    func dropAllTakesAfterRecording() {
        guard !takesAfterRecording.isEmpty else { return }
        takesAfterRecording.removeAll()
    }

    /// Captions decode live, as a take does: a take waiting for the recording stays out of their way.
    func liveCaptionsActiveChanged(_ active: Bool) {
        if active {
            preemptTakeAfterRecording()
        } else {
            pumpTakesAfterRecording()
        }
    }

    /// Still in the library without words, and no other run has been asked for it.
    private func takeStillWaits(_ id: LibraryEntry.ID) -> Bool {
        guard let entry = libraryEntry(id: id), entry.modelName.isEmpty, Self.hasStoredAudio(entry) else { return false }
        if retranscribeRequest?.entryID == id || deferredReruns.contains(where: { $0.entryID == id }) { return false }
        return !batchJobs.contains { batchReruns[$0.id]?.entryID == id }
    }

    private func runTakeAfterRecording(_ id: LibraryEntry.ID, generation: Int) async {
        var engineFile: URL?
        defer { discardMeetingScratch([engineFile]) }
        do {
            if let record = micTrackRecords[id] { _ = await foldWaitingMicTrack(record, intoEntry: id, notifies: false) }
            let loaded = try await library.load(id)
            guard let audio = loaded.document.audioURL else {
                throw ParolaError.ioError(String(localized: "This transcript came in without its audio."))
            }
            let source = loaded.entry.manifest.source
            let options = currentOptions(for: source)
            let transcript = try await transcribeTakeAudio(
                url: audio, engineFile: &engineFile, source: source, options: options, handlers: TranscribeHandlers()
            )
            try Task.checkCancellation()
            guard takesAfterRecording.isRunning(id, generation: generation) else { return }
            takesAfterRecording.finish(id, generation: generation)
            if libraryEntry(id: id) != nil {
                var landing = RunLanding.retriedTake(of: loaded, transcript: transcript, audio: audio)
                landing.noteTranscribedAgain(options.task == .transcribe)
                _ = try? await land(landing).value
            }
        } catch {
            guard !Task.isCancelled, takesAfterRecording.isRunning(id, generation: generation) else { return }
            takesAfterRecording.finish(id, generation: generation)
            if libraryEntry(id: id) != nil { reportTakeAfterRecordingFailure(id, error) }
        }
        pumpLivePasses()
        pumpWatchedLane()
    }

    private func reportTakeAfterRecordingFailure(_ id: LibraryEntry.ID, _ error: any Error) {
        ParolaLog.error(.library, "a take that waited for a recording failed to transcribe", [.error: .error(error)])
        exportNotice = ExportNotice(
            message: Self.transcriptionFailureMessage(for: error) + " " + String(localized: "The audio was saved to your library."),
            failures: [], folder: nil, tone: .failure,
            actions: [
                ExportNotice.Action(title: String(localized: "Open"), handler: .openEntry(id)),
                ExportNotice.Action(title: String(localized: "Transcribe"), handler: .transcribeEntry(id)),
            ]
        )
    }
}
