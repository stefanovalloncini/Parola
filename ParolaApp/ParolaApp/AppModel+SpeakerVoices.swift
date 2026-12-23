import Foundation
import ParolaCore

/// How the app hears a speaker's voice in an entry's stored audio.
protocol SpeakerVoiceSampling: Sendable {
    func sample(
        speaker: String, in transcript: Transcript, audioURL: URL, channel: VoiceChannel, entryID: String,
        source: VoiceSource
    ) async -> VoiceSample?
    /// Keeps the speaker model loaded while `body` runs over many entries.
    @MainActor func withBatch(_ body: @MainActor () async -> Void) async
    func modelInstalled() -> Bool
    func downloadModel() async throws
}

struct ModelSpeakerVoiceSampling: SpeakerVoiceSampling {
    let sampler = SpeakerVoiceSampler()
    var fetch: @Sendable () async throws -> Void = { try await SpeakerVoiceSampler.downloadModel() }

    func sample(
        speaker: String, in transcript: Transcript, audioURL: URL, channel: VoiceChannel, entryID: String,
        source: VoiceSource
    ) async -> VoiceSample? {
        await sampler.sample(
            speaker: speaker, in: transcript, audioURL: audioURL, channel: channel, entryID: entryID, source: source
        )
    }

    @MainActor func withBatch(_ body: @MainActor () async -> Void) async {
        await sampler.withBatch { await body() }
    }

    func modelInstalled() -> Bool {
        SpeakerVoiceSampler.modelInstalled()
    }

    func downloadModel() async throws {
        try await fetch()
    }
}

/// Learn Voices from My Transcripts, as the settings show it.
enum VoiceLearning: Equatable, Sendable {
    case idle
    case running(done: Int, total: Int, learned: Int)
    case finished(learned: Int)
    /// The voice model isn't on this Mac and could not be fetched.
    case modelUnavailable
}

/// What the app keeps for this launch about a name it made by voice: the label it stands under, and the mark while
/// its person is out of the speaker map, so an undo that brings them back brings the mark back too. A name written
/// this launch also keeps the segments it was written on and the last undo step registered before it.
struct VoiceNameTrace {
    var label: String
    var detached: NamedByVoice?
    var segments: Set<TranscriptSegment.ID>?
    var afterUndoStep = 0
}

/// The voices store and what the app mirrors of it. The per-entry marks are kept here first and written to the store
/// after, in order, so a reconcile reads the marks and the speaker map of the same moment.
@MainActor
@Observable
final class SpeakerVoiceRecognition {
    @ObservationIgnored let store: SpeakerVoiceStore
    @ObservationIgnored var sampling: any SpeakerVoiceSampling = ModelSpeakerVoiceSampling()
    /// How long a landing waits for its voice names before its exports, delivery and AI card go on without them.
    @ObservationIgnored var deadline: Duration = .seconds(4)
    fileprivate(set) var entryStates: [String: EntryVoiceState] = [:]
    fileprivate(set) var peopleWithVoice: Set<UUID> = []
    fileprivate(set) var peopleNotRecognized: Set<UUID> = []
    fileprivate(set) var problem: SpeakerVoiceStore.FileProblem?
    fileprivate(set) var learning: VoiceLearning = .idle
    fileprivate(set) var modelUnavailable = false
    @ObservationIgnored fileprivate var queue: Task<Void, Never>?
    @ObservationIgnored fileprivate var reconciles: [String: (serial: Int, task: Task<Int, Never>)] = [:]
    @ObservationIgnored fileprivate var reconcileTail: Task<Int, Never>?
    @ObservationIgnored fileprivate var namings: [String: (serial: Int, task: Task<[String: String], Never>)] = [:]
    @ObservationIgnored fileprivate var serial = 0
    @ObservationIgnored fileprivate var learnTask: Task<Void, Never>?
    @ObservationIgnored fileprivate var modelFetch: Task<Bool, Never>?
    @ObservationIgnored fileprivate var waitingForModel: Set<String> = []
    @ObservationIgnored fileprivate var traces: [String: [UUID: VoiceNameTrace]] = [:]
    @ObservationIgnored fileprivate var undoSteps = 0

    init(directory: URL) {
        let store = SpeakerVoiceStore(directory: directory)
        self.store = store
        queue = Task { [weak self] in
            let states = await store.entryStates
            let off = await store.peopleNotRecognized
            let voiced = Set(await store.voices.keys)
            let voicesProblem = await store.voicesFileProblem
            let stateProblem = await store.stateFileProblem
            guard let self else { return }
            entryStates = states
            peopleNotRecognized = off
            peopleWithVoice = voiced
            problem = voicesProblem ?? stateProblem
        }
    }
}

extension AppModel {

    // MARK: - What the views read

    func voiceNames(inEntry entryID: LibraryEntry.ID) -> [UUID: NamedByVoice] {
        speakerVoices.entryStates[entryID]?.named ?? [:]
    }

    /// The open entry's speakers named by voice, by person.
    var openEntryVoiceNames: [UUID: NamedByVoice] {
        selectedEntryID.map(voiceNames(inEntry:)) ?? [:]
    }

    var peopleWithVoice: Set<UUID> { speakerVoices.peopleWithVoice }

    var peopleNotRecognized: Set<UUID> { speakerVoices.peopleNotRecognized }

    /// The voices file came from a newer Parola, or could not be read and was moved aside.
    var voiceStoreProblem: SpeakerVoiceStore.FileProblem? { speakerVoices.problem }

    var voiceLearning: VoiceLearning { speakerVoices.learning }

    /// The voice model could not be fetched: the download policy refused it or the disk had no room. Turning voice
    /// recognition on again, or Learn Voices, tries again.
    var voiceModelUnavailable: Bool { speakerVoices.modelUnavailable }

    nonisolated static func speakerVoicesDirectory(_ bootstrap: AppBootstrap) -> URL {
        if let library = bootstrap.library { return library }
        guard bootstrap.mode == .normal, !bootstrap.sideEffects.isEmpty else {
            return URL.temporaryDirectory.appending(path: "parola-voices-\(UUID().uuidString)", directoryHint: .isDirectory)
        }
        return SpeakerVoiceStore.defaultDirectory
    }

    // MARK: - The store, in order

    /// Runs after every store write queued before it, so what it reads includes them.
    @discardableResult
    func withVoiceStore<T: Sendable>(_ work: @escaping @Sendable (SpeakerVoiceStore) async -> T) async -> T {
        await queueVoiceStore(work).value
    }

    @discardableResult
    private func queueVoiceStore<T: Sendable>(_ work: @escaping @Sendable (SpeakerVoiceStore) async -> T) -> Task<T, Never> {
        let voices = speakerVoices
        let previous = voices.queue
        let store = voices.store
        let task = Task {
            await previous?.value
            return await work(store)
        }
        voices.queue = Task { _ = await task.value }
        return task
    }

    func awaitVoiceStore() async {
        await speakerVoices.queue?.value
    }

    /// Waits until the map writes, reconciles, namings and store writes in flight are all done.
    func awaitVoiceWork() async {
        let voices = speakerVoices
        while true {
            await peopleController.awaitSpeakerAssignmentWrites()
            if let naming = voices.namings.first {
                _ = await naming.value.task.value
                if voices.namings[naming.key]?.serial == naming.value.serial { voices.namings[naming.key] = nil }
            } else if let reconcile = voices.reconciles.first {
                _ = await reconcile.value.task.value
                if voices.reconciles[reconcile.key]?.serial == reconcile.value.serial { voices.reconciles[reconcile.key] = nil }
            } else {
                break
            }
        }
        await awaitVoiceStore()
    }

    private func editVoiceState(_ entryID: LibraryEntry.ID, _ change: (inout EntryVoiceState) -> Void) {
        var state = speakerVoices.entryStates[entryID] ?? EntryVoiceState()
        change(&state)
        let kept = state.named.isEmpty && state.rejected.isEmpty ? nil : state
        if speakerVoices.entryStates[entryID] != kept { speakerVoices.entryStates[entryID] = kept }
    }

    func refreshVoiceMirrors() async {
        let (voiced, off) = await withVoiceStore { store in
            (Set(await store.voices.keys), await store.peopleNotRecognized)
        }
        if speakerVoices.peopleWithVoice != voiced { speakerVoices.peopleWithVoice = voiced }
        if speakerVoices.peopleNotRecognized != off { speakerVoices.peopleNotRecognized = off }
    }

    /// The switch went off: what runs stops, and nothing new is sampled. On, a model fetch refused earlier may be tried
    /// again.
    func voiceRecognitionSwitched() {
        let voices = speakerVoices
        guard !settings.voiceRecognitionEnabled else {
            if voices.modelUnavailable { voices.modelUnavailable = false }
            return
        }
        voices.learnTask?.cancel()
        for running in voices.reconciles.values { running.task.cancel() }
        for running in voices.namings.values { running.task.cancel() }
        voices.waitingForModel = []
    }

    // MARK: - Learning a voice from the speaker map

    /// Every change to an entry's speaker map ends here once it is written.
    func voiceMapChanged(_ entryID: LibraryEntry.ID) {
        guard voiceWorkMayMatter(entryID) else { return }
        requestVoiceReconcile(entryID)
    }

    /// With the switch off, no voices and nothing marked in the entry, there is nothing to learn, drop or put back.
    private func voiceWorkMayMatter(_ entryID: LibraryEntry.ID) -> Bool {
        settings.voiceRecognitionEnabled || !speakerVoices.peopleWithVoice.isEmpty || speakerVoices.entryStates[entryID] != nil
            || speakerVoices.traces[entryID] != nil
    }

    /// One reconcile at a time across the library, at utility priority, in the order asked: a newer request for an
    /// entry cancels its older one and goes to the back. Gives how many voices it learned.
    @discardableResult
    func requestVoiceReconcile(_ entryID: LibraryEntry.ID) -> Task<Int, Never> {
        let voices = speakerVoices
        voices.reconciles[entryID]?.task.cancel()
        let earlier = voices.reconcileTail
        voices.serial &+= 1
        let serial = voices.serial
        let task = Task(priority: .utility) { [weak self] () -> Int in
            _ = await earlier?.value
            guard let self, !Task.isCancelled else { return 0 }
            let learned = await reconcileVoices(of: entryID)
            if speakerVoices.reconciles[entryID]?.serial == serial { speakerVoices.reconciles[entryID] = nil }
            return learned
        }
        voices.reconciles[entryID] = (serial, task)
        voices.reconcileTail = task
        return task
    }

    private struct VoiceEntry {
        let entry: LibraryEntry
        let audio: URL?
        let twoChannel: Bool

        var hearable: Bool { audio != nil && entry.manifest.conversationSpeakers == nil }
        var channel: VoiceChannel { twoChannel ? .left : .mixed }
        var source: VoiceSource {
            switch entry.manifest.source {
            case .systemAudio: .farSide
            case .microphone: .room
            case .file, .web: .file
            }
        }
    }

    private func voiceEntry(_ entryID: LibraryEntry.ID) async -> VoiceEntry? {
        var entry = libraryEntry(id: entryID)
        if entry == nil { entry = try? await library.load(entryID).entry }
        guard let entry, entry.deletedAt == nil else { return nil }
        let audio = try? Self.storedAudioURL(of: entry)
        var twoChannel = false
        if let audio, entry.manifest.source == .systemAudio {
            twoChannel = await isMeetingStereo(audio, source: entry.manifest.source)
        }
        return VoiceEntry(entry: entry, audio: audio, twoChannel: twoChannel)
    }

    private func voiceSpeakerMap(of entryID: LibraryEntry.ID, fallback: [String: UUID]) -> [String: UUID] {
        libraryEntry(id: entryID)?.speakerAssignments ?? fallback
    }

    /// The Me side of a two-channel meeting is known by its channel, never by its voice.
    private func isMeSide(label: String?, person: UUID?, in voiceEntry: VoiceEntry) -> Bool {
        guard voiceEntry.twoChannel else { return false }
        if let person, person == peopleController.mePerson?.id { return true }
        guard let label else { return false }
        return label == meetingMeLabel || label == Self.meLabel()
    }

    /// The people whose voice this entry may teach, each under the label that stands for them now.
    private func learnablePairs(
        map: [String: UUID], state: EntryVoiceState, in voiceEntry: VoiceEntry
    ) -> [UUID: String] {
        var pairs: [UUID: String] = [:]
        for (label, person) in map.sorted(by: { $0.key < $1.key }) where pairs[person] == nil {
            guard state.named[person] == nil, !speakerVoices.peopleNotRecognized.contains(person),
                  self.peopleController.person(id: person) != nil, !isMeSide(label: label, person: person, in: voiceEntry) else { continue }
            pairs[person] = label
        }
        return pairs
    }

    private func reconcileVoices(of entryID: LibraryEntry.ID) async -> Int {
        let held = await withVoiceStore { store in
            await store.voices.compactMapValues { samples in samples.first { $0.entryID == entryID }?.speaker }
        }
        guard !Task.isCancelled else { return 0 }
        let marked = hasVoiceMarks(entryID)
        guard settings.voiceRecognitionEnabled || marked || !held.isEmpty else { return 0 }
        guard let voiceEntry = await voiceEntry(entryID), !Task.isCancelled else { return 0 }
        let map = voiceSpeakerMap(of: entryID, fallback: voiceEntry.entry.speakerAssignments)
        settleVoiceMarks(in: entryID, map: map)
        let state = speakerVoices.entryStates[entryID] ?? EntryVoiceState()
        let conversation = voiceEntry.entry.manifest.conversationSpeakers != nil
        let wanted = conversation ? [:] : learnablePairs(map: map, state: state, in: voiceEntry)
        let gone = held.keys.filter { wanted[$0] == nil }
        for person in gone { queueVoiceStore { _ = await $0.removeSample(entryID: entryID, person: person) } }
        let unheard = wanted.filter { held[$0.key] != $0.value }
        guard settings.voiceRecognitionEnabled, !unheard.isEmpty, let audio = voiceEntry.audio,
              let transcript = await voiceTranscript(of: entryID), !Task.isCancelled else {
            if !gone.isEmpty || marked { await refreshVoiceMirrors() }
            return 0
        }
        // A sample under a label that was only renamed still holds this person's speech; one under a label that now
        // stands for another speaker is heard again.
        let labels = Set(transcript.uniqueSpeakers)
        let moved = Set(unheard.keys.filter { person in
            held[person].map { labels.contains($0) && map[$0] != person } ?? false
        })
        let hearing = unheard.filter { held[$0.key] == nil || moved.contains($0.key) }
        let sampling = speakerVoices.sampling
        guard !hearing.isEmpty, sampling.modelInstalled() else {
            if !gone.isEmpty || marked { await refreshVoiceMirrors() }
            if !hearing.isEmpty { fetchVoiceModel(thenReconcile: entryID) }
            return 0
        }
        var learned = 0
        for (person, label) in hearing.sorted(by: { $0.value < $1.value }) {
            guard !Task.isCancelled else { break }
            let sample = await sampling.sample(
                speaker: label, in: transcript, audioURL: audio, channel: voiceEntry.channel, entryID: entryID,
                source: voiceEntry.source
            )
            guard !Task.isCancelled, settings.voiceRecognitionEnabled else { break }
            let now = learnablePairs(
                map: voiceSpeakerMap(of: entryID, fallback: voiceEntry.entry.speakerAssignments),
                state: speakerVoices.entryStates[entryID] ?? EntryVoiceState(), in: voiceEntry
            )
            guard now[person] == label else { continue }
            guard let sample else {
                guard moved.contains(person) else { continue }
                queueVoiceStore { _ = await $0.removeSample(entryID: entryID, person: person) }
                continue
            }
            if await withVoiceStore({ await $0.add(sample, for: person) }) { learned += 1 }
        }
        await refreshVoiceMirrors()
        if learned > 0 { ParolaLog.info(.models, "voices learned", [.count: .int(learned)]) }
        return learned
    }

    private func hasVoiceMarks(_ entryID: LibraryEntry.ID) -> Bool {
        !(speakerVoices.entryStates[entryID]?.named.isEmpty ?? true)
            || speakerVoices.traces[entryID]?.values.contains { $0.detached != nil } == true
    }

    /// A voice name whose person left the map loses its mark, kept aside for this launch: when the person comes back
    /// under the label they left, as an undo brings them, the mark comes back and the name is still not learned.
    private func settleVoiceMarks(in entryID: LibraryEntry.ID, map: [String: UUID]) {
        let state = speakerVoices.entryStates[entryID] ?? EntryVoiceState()
        var labels: [UUID: [String]] = [:]
        for (label, person) in map { labels[person, default: []].append(label) }
        for (person, mark) in state.named {
            if let label = labels[person]?.min() {
                speakerVoices.traces[entryID, default: [:]][person, default: VoiceNameTrace(label: label)].label = label
                continue
            }
            let label = speakerVoices.traces[entryID]?[person]?.label ?? self.peopleController.person(id: person)?.name ?? mark.previousSpeaker
            speakerVoices.traces[entryID, default: [:]][person, default: VoiceNameTrace(label: label)].detached = mark
            editVoiceState(entryID) { $0.named[person] = nil }
            queueVoiceStore { _ = await $0.unassign(entryID: entryID, person: person) }
        }
        for (person, trace) in speakerVoices.traces[entryID] ?? [:] {
            guard let mark = trace.detached, labels[person]?.contains(trace.label) == true,
                  !state.rejected.contains(person) else { continue }
            speakerVoices.traces[entryID]?[person]?.detached = nil
            markNamedByVoice([person: mark], in: entryID)
        }
    }

    private func dropVoiceTrace(of person: UUID, in entryID: LibraryEntry.ID) {
        speakerVoices.traces[entryID]?[person] = nil
        if speakerVoices.traces[entryID]?.isEmpty == true { speakerVoices.traces[entryID] = nil }
    }

    private func forgetVoiceTraces(of person: UUID) {
        for entryID in Array(speakerVoices.traces.keys) { dropVoiceTrace(of: person, in: entryID) }
    }

    // MARK: - Undo past a voice name

    /// Numbers each undo step as it is registered, so a step undone or redone can be told from the voice names
    /// written after it.
    func numberUndoStep() -> Int {
        speakerVoices.undoSteps &+= 1
        return speakerVoices.undoSteps
    }

    /// Runs an undo or redo step. One registered before a voice name was written can put back a transcript from
    /// before the name: a name whose person no longer holds the segments it was written on loses its mark, and its
    /// map key goes when its label is gone.
    func revertUndoStep(_ step: Int, _ revert: () -> Void) {
        revert()
        guard let entryID = selectedEntryID, let current = transcript,
              let crossed = speakerVoices.traces[entryID]?.filter({ $0.value.afterUndoStep >= step }), !crossed.isEmpty
        else { return }
        let map = peopleController.speakerAssignments
        let labels = Set(current.uniqueSpeakers)
        var stale: [String] = []
        var dropped = false
        for (person, trace) in crossed {
            let keys = map.filter { $0.value == person }.map(\.key)
            let held = Set(keys).intersection(labels)
            let segments = Set(current.segments.filter { held.contains($0.speaker ?? "") }.map(\.id))
            let marked = speakerVoices.entryStates[entryID]?.named[person] != nil
            if marked, segments == trace.segments { continue }
            dropVoiceTrace(of: person, in: entryID)
            guard marked else { continue }
            editVoiceState(entryID) { $0.named[person] = nil }
            queueVoiceStore { _ = await $0.unassign(entryID: entryID, person: person) }
            stale += keys.filter { !labels.contains($0) }
            dropped = true
        }
        if !stale.isEmpty { peopleController.applySpeakerAssignmentEdit(SpeakerAssignmentEdit(clear: stale)) }
        if dropped { requestVoiceReconcile(entryID) }
    }

    private func voiceTranscript(of entryID: LibraryEntry.ID) async -> Transcript? {
        if entryID == selectedEntryID, let transcript { return transcript }
        return try? await library.load(entryID).document.transcript
    }

    private func fetchVoiceModel(thenReconcile entryID: LibraryEntry.ID) {
        guard !speakerVoices.modelUnavailable else { return }
        speakerVoices.waitingForModel.insert(entryID)
        fetchVoiceModel()
    }

    /// One fetch of the speaker model at a time, through the download policy and the room check. The entries that
    /// waited for it are reconciled after, one at a time; a refusal holds until it is asked for again.
    @discardableResult
    private func fetchVoiceModel() -> Task<Bool, Never>? {
        let voices = speakerVoices
        if let running = voices.modelFetch { return running }
        guard !voices.modelUnavailable else { return nil }
        let sampling = voices.sampling
        let fetch = Task { [weak self] () -> Bool in
            var fetched = true
            do {
                try await sampling.downloadModel()
            } catch {
                fetched = false
                ParolaLog.notice(.models, "voice model not fetched", [.error: .error(error)])
            }
            guard let self else { return fetched }
            let waiting = speakerVoices.waitingForModel
            speakerVoices.waitingForModel = []
            speakerVoices.modelFetch = nil
            if speakerVoices.modelUnavailable == fetched { speakerVoices.modelUnavailable = !fetched }
            if fetched, settings.voiceRecognitionEnabled { for id in waiting.sorted() { requestVoiceReconcile(id) } }
            return fetched
        }
        voices.modelFetch = fetch
        return fetch
    }

    private func voiceModelReady() async -> Bool {
        if speakerVoices.sampling.modelInstalled() { return true }
        return await fetchVoiceModel()?.value ?? false
    }

    // MARK: - Naming speakers by voice

    private static let voiceNamingKinds: Set<RunLanding.Kind> = [
        .file, .link, .recording, .batchJob, .queuedLink, .rerun, .retriedTake, .arrival, .backgroundArrival, .backgroundTake,
        .backgroundRun, .livePass,
    ]

    /// Labels the speaker detection made, in the words it makes them.
    nonisolated static func isDetectedSpeakerLabel(_ label: String) -> Bool {
        guard label.hasPrefix("Speaker ") else { return false }
        let number = label.dropFirst("Speaker ".count)
        return !number.isEmpty && number.allSatisfy(\.isASCII) && number.allSatisfy(\.isNumber) && number.first != "0"
    }

    /// Whether a landing will wait for voice names, so its batch sidecars are written after them.
    func voiceNamingMayRun(on landing: RunLanding) -> Bool {
        settings.voiceRecognitionEnabled && !speakerVoices.peopleWithVoice.isEmpty && Self.voiceNamingKinds.contains(landing.kind)
            && landing.conversationSpeakers == nil
            && landing.transcript.uniqueSpeakers.contains(where: Self.isDetectedSpeakerLabel)
    }

    /// The landing as its steps should see it: with the voice names when they came within the deadline. Past it the
    /// landing goes on as it is, and the names are written when they come.
    func namesByVoice(_ landing: RunLanding, entry: LibraryEntry?) async -> RunLanding {
        guard let entry, Self.voiceNamingKinds.contains(landing.kind) else { return landing }
        let redo = landing.rerunEntryID != nil
        guard (redo && voiceWorkMayMatter(entry.id)) || voiceNamingMayRun(on: landing) else { return landing }
        let started = ContinuousClock.now
        let naming = startVoiceNaming(in: entry.id, transcript: landing.transcript, redo: redo)
        let renames = await AsyncTimeout.run(speakerVoices.deadline, clock: clock) { await naming.value }
        guard let renames else {
            ParolaLog.info(.models, "voice names past the landing's deadline", [.elapsed: .duration(ContinuousClock.now - started)])
            return landing
        }
        guard !renames.isEmpty else { return landing }
        var named = landing
        named.transcript = landing.transcript.renamingSpeakers(renames)
        return named
    }

    /// A redo is about to replace the entry's transcript: a voice pass still running on the old one writes nothing.
    func voiceTranscriptReplacing(_ entryID: LibraryEntry.ID) {
        speakerVoices.namings.removeValue(forKey: entryID)?.task.cancel()
    }

    /// Detect Speakers Again replaced the open entry's speakers: the old voice names go, and its new ones are matched.
    func nameSpeakersByVoice(afterDetectingIn entryID: LibraryEntry.ID) {
        guard selectedEntryID == entryID, let transcript, voiceWorkMayMatter(entryID) else { return }
        startVoiceNaming(in: entryID, transcript: transcript, redo: true)
    }

    /// Names the entry's detected speakers whose voice is known. Gives the labels it renamed, to the names they took.
    @discardableResult
    private func startVoiceNaming(
        in entryID: LibraryEntry.ID, transcript: Transcript, redo: Bool
    ) -> Task<[String: String], Never> {
        let voices = speakerVoices
        voices.namings[entryID]?.task.cancel()
        voices.serial &+= 1
        let serial = voices.serial
        let task = Task { [weak self] () -> [String: String] in
            guard let self else { return [:] }
            await awaitVoiceStore()
            if redo {
                editVoiceState(entryID) { $0.named = [:] }
                speakerVoices.traces[entryID] = nil
                queueVoiceStore { await $0.clearNamed(entryID: entryID) }
            }
            let renames = await nameByVoice(in: entryID, transcript: transcript, serial: serial)
            if redo { requestVoiceReconcile(entryID) }
            if speakerVoices.namings[entryID]?.serial == serial { speakerVoices.namings[entryID] = nil }
            return renames
        }
        voices.namings[entryID] = (serial, task)
        return task
    }

    private func nameByVoice(in entryID: LibraryEntry.ID, transcript: Transcript, serial: Int) async -> [String: String] {
        let detected = transcript.uniqueSpeakers.filter { Self.isDetectedSpeakerLabel($0) && $0 != VoiceMatcher.unknownSpeaker }
        guard settings.voiceRecognitionEnabled, !speakerVoices.peopleWithVoice.isEmpty, !detected.isEmpty else { return [:] }
        let known = await withVoiceStore { await $0.voices }
            .filter { peopleController.person(id: $0.key) != nil && !speakerVoices.peopleNotRecognized.contains($0.key) }
        guard !known.isEmpty, let voiceEntry = await voiceEntry(entryID), voiceEntry.hearable,
              let audio = voiceEntry.audio else { return [:] }
        let map = voiceSpeakerMap(of: entryID, fallback: voiceEntry.entry.speakerAssignments)
        let candidates = detected.filter { map[$0] == nil && !isMeSide(label: $0, person: nil, in: voiceEntry) }
        guard !candidates.isEmpty, !Task.isCancelled else { return [:] }
        let sampling = speakerVoices.sampling
        guard sampling.modelInstalled() else {
            fetchVoiceModel(thenReconcile: entryID)
            return [:]
        }
        let started = ContinuousClock.now
        var heard: [VoiceCandidate] = []
        await sampling.withBatch {
            for label in candidates {
                guard !Task.isCancelled else { return }
                let sample = await sampling.sample(
                    speaker: label, in: transcript, audioURL: audio, channel: voiceEntry.channel, entryID: entryID,
                    source: voiceEntry.source
                )
                guard let sample else { continue }
                heard.append(VoiceCandidate(
                    speaker: label, embedding: sample.embedding, seconds: sample.seconds, source: sample.source
                ))
            }
        }
        guard !Task.isCancelled, settings.voiceRecognitionEnabled else { return [:] }
        var present = Set(map.values)
        for label in transcript.uniqueSpeakers { if let named = peopleController.person(named: label) { present.insert(named.id) } }
        if voiceEntry.twoChannel, let me = peopleController.mePerson { present.insert(me.id) }
        let rejected = speakerVoices.entryStates[entryID]?.rejected ?? []
        let matches = VoiceMatcher.match(heard, against: known, present: present, rejected: rejected)
        ParolaLog.info(
            .models, "voices matched",
            [.count: .int(matches.count), .analyzed: .int(heard.count), .elapsed: .duration(ContinuousClock.now - started)]
        )
        guard !matches.isEmpty, speakerVoices.namings[entryID]?.serial == serial else { return [:] }
        let segments = Dictionary(uniqueKeysWithValues: matches.map { ($0.speaker, Self.segmentIDs(of: $0.speaker, in: transcript)) })
        return await applyVoiceNames(matches, in: entryID, segments: segments, serial: serial)
    }

    private nonisolated static func segmentIDs(of label: String, in transcript: Transcript) -> Set<TranscriptSegment.ID> {
        Set(transcript.segments.filter { $0.speaker == label }.map(\.id))
    }

    private struct VoiceNames {
        var renames: [String: String] = [:]
        var edit = SpeakerAssignmentEdit()
        var marks: [UUID: NamedByVoice] = [:]

        /// The names of these heard labels, with the marks `planned` gave their people.
        func only(_ labels: some Sequence<String>, marks planned: [UUID: NamedByVoice]) -> VoiceNames {
            var kept = VoiceNames()
            for label in labels {
                guard let name = renames[label], let person = edit.assign[name], let mark = planned[person] else { continue }
                kept.renames[label] = name
                kept.edit.assign[name] = person
                kept.marks[person] = mark
            }
            return kept
        }
    }

    /// Writes each name the way a hand assignment is written, minus the undo, and only while the label still holds the
    /// speech it was heard in and nobody has claimed it or the person since. The marks reach the voices file first, so
    /// no transcript, export or delivery carries a voice name without its mark.
    private func applyVoiceNames(
        _ matches: [VoiceMatch], in entryID: LibraryEntry.ID, segments: [String: Set<TranscriptSegment.ID>], serial: Int
    ) async -> [String: String] {
        guard let planned = await voiceNamesNow(for: matches, in: entryID, segments: segments), !planned.renames.isEmpty,
              speakerVoices.namings[entryID]?.serial == serial else { return [:] }
        let marks = planned.marks
        await withVoiceStore { store in
            for (person, mark) in marks {
                await store.markNamedByVoice(
                    entryID: entryID, person: person, similarity: mark.similarity,
                    previousSpeaker: mark.previousSpeaker, at: mark.date
                )
            }
        }
        let written = await writeVoiceNames(planned, matches: matches, in: entryID, segments: segments, serial: serial)
        let unwritten = Set(marks.keys).subtracting(written.marks.keys)
        if !unwritten.isEmpty {
            // Confirm drops the mark and nothing else.
            queueVoiceStore { store in for person in unwritten { _ = await store.confirm(entryID: entryID, person: person) } }
        }
        return written.renames
    }

    /// The names as the entry stands now, after the marks were written: what the user changed meanwhile wins.
    private func writeVoiceNames(
        _ planned: VoiceNames, matches: [VoiceMatch], in entryID: LibraryEntry.ID,
        segments: [String: Set<TranscriptSegment.ID>], serial: Int
    ) async -> VoiceNames {
        let wanted = matches.filter { planned.marks[$0.person] != nil }
        guard speakerVoices.namings[entryID]?.serial == serial else { return VoiceNames() }
        if entryID == selectedEntryID, let current = transcript {
            let checked = voiceNames(
                for: wanted, in: current, map: voiceSpeakerMap(of: entryID, fallback: [:]), entryID: entryID, segments: segments
            )
            let names = checked.only(checked.renames.keys, marks: planned.marks)
            guard !names.renames.isEmpty else { return names }
            noteVoiceNames(names, in: entryID, segments: segments)
            applyTranscriptEdit(
                current.renamingSpeakers(names.renames), actionName: String(localized: "Assign Speaker"),
                assignments: names.edit, undoable: false
            )
            let renames = names.renames
            _ = try? await library.mutateTranscript(for: entryID) { $0 = $0.renamingSpeakers(renames) }
            return names
        }
        guard let checked = await voiceNamesNow(for: wanted, in: entryID, segments: segments), !checked.renames.isEmpty,
              speakerVoices.namings[entryID]?.serial == serial else { return VoiceNames() }
        let renames = checked.renames
        guard let updated = try? await library.mutateTranscript(for: entryID, { stored in
            stored = stored.renamingSpeakers(renames.filter { label, name in
                Self.segmentIDs(of: label, in: stored) == segments[label] && !stored.uniqueSpeakers.contains(name)
            })
        }) else { return VoiceNames() }
        let written = renames.filter { Self.segmentIDs(of: $0.value, in: updated) == segments[$0.key] }.keys
        let names = checked.only(written, marks: planned.marks)
        guard !names.renames.isEmpty else { return names }
        noteVoiceNames(names, in: entryID, segments: segments)
        patchLibraryEntry(id: entryID) { names.edit.apply(to: &$0.speakerAssignments) }
        peopleController.scheduleAssignmentWrite(for: entryID) { names.edit.apply(to: &$0) }
        if selectedEntryID == entryID, let current = transcript {
            applyTranscriptEdit(
                current.renamingSpeakers(names.renames), actionName: String(localized: "Assign Speaker"), undoable: false
            )
        }
        return names
    }

    private func voiceNamesNow(
        for matches: [VoiceMatch], in entryID: LibraryEntry.ID, segments: [String: Set<TranscriptSegment.ID>]
    ) async -> VoiceNames? {
        if entryID == selectedEntryID, let current = transcript {
            let map = voiceSpeakerMap(of: entryID, fallback: [:])
            return voiceNames(for: matches, in: current, map: map, entryID: entryID, segments: segments)
        }
        guard let loaded = try? await library.load(entryID), loaded.entry.deletedAt == nil else { return nil }
        let map = voiceSpeakerMap(of: entryID, fallback: loaded.entry.speakerAssignments)
        return voiceNames(for: matches, in: loaded.document.transcript, map: map, entryID: entryID, segments: segments)
    }

    private func voiceNames(
        for matches: [VoiceMatch], in transcript: Transcript, map: [String: UUID], entryID: LibraryEntry.ID,
        segments: [String: Set<TranscriptSegment.ID>]
    ) -> VoiceNames {
        let state = speakerVoices.entryStates[entryID] ?? EntryVoiceState()
        let labels = Set(transcript.uniqueSpeakers)
        var taken = Set(map.values)
        var names = VoiceNames()
        for match in matches {
            guard settings.voiceRecognitionEnabled, let person = peopleController.person(id: match.person), !taken.contains(person.id),
                  !state.rejected.contains(person.id), !speakerVoices.peopleNotRecognized.contains(person.id),
                  map[match.speaker] == nil, !labels.contains(person.name), names.edit.assign[person.name] == nil,
                  Self.segmentIDs(of: match.speaker, in: transcript) == segments[match.speaker] else { continue }
            taken.insert(person.id)
            names.renames[match.speaker] = person.name
            names.edit.assign[person.name] = person.id
            names.marks[person.id] = NamedByVoice(similarity: match.similarity, date: Date(), previousSpeaker: match.speaker)
        }
        return names
    }

    /// The marks in the app's mirror, in the same turn as the map edit that applies their names.
    private func noteVoiceNames(
        _ names: VoiceNames, in entryID: LibraryEntry.ID, segments: [String: Set<TranscriptSegment.ID>]
    ) {
        for (heard, name) in names.renames {
            guard let person = names.edit.assign[name], let mark = names.marks[person] else { continue }
            editVoiceState(entryID) { $0.named[person] = mark }
            speakerVoices.traces[entryID, default: [:]][person] = VoiceNameTrace(
                label: name, segments: segments[heard], afterUndoStep: speakerVoices.undoSteps
            )
        }
    }

    private func markNamedByVoice(_ marks: [UUID: NamedByVoice], in entryID: LibraryEntry.ID) {
        for (person, mark) in marks {
            editVoiceState(entryID) { $0.named[person] = mark }
            queueVoiceStore {
                await $0.markNamedByVoice(
                    entryID: entryID, person: person, similarity: mark.similarity,
                    previousSpeaker: mark.previousSpeaker, at: mark.date
                )
            }
        }
    }

    // MARK: - Answering a voice name

    /// The user agrees: the mark goes, and the speaker teaches the person's voice like a name typed by hand.
    func confirmVoiceName(person: UUID) async {
        await awaitVoiceStore()
        guard let entryID = selectedEntryID, voiceNames(inEntry: entryID)[person] != nil else { return }
        editVoiceState(entryID) { $0.named[person] = nil }
        dropVoiceTrace(of: person, in: entryID)
        queueVoiceStore { _ = await $0.confirm(entryID: entryID, person: person) }
        _ = await requestVoiceReconcile(entryID).value
    }

    /// Not Them: the speaker gets its old label back and the person is never offered for this entry again.
    func rejectVoiceName(person: UUID) async {
        await awaitVoiceStore()
        guard let entryID = selectedEntryID, let mark = voiceNames(inEntry: entryID)[person] else { return }
        notThem(person, mark: mark, in: entryID)
        await peopleController.awaitSpeakerAssignmentWrites()
    }

    private static var notThemActionName: String { String(localized: "Not Them") }

    private func notThem(_ person: UUID, mark: NamedByVoice, in entryID: LibraryEntry.ID) {
        guard selectedEntryID == entryID, let current = transcript else { return }
        let labels = peopleController.speakerAssignments.filter { $0.value == person }.map(\.key).sorted()
        let inUse = Set(current.uniqueSpeakers).subtracting(labels)
        let restored = inUse.contains(mark.previousSpeaker) ? Self.freeSpeakerLabel(avoiding: inUse) : mark.previousSpeaker
        editVoiceState(entryID) { state in
            state.named[person] = nil
            state.rejected.insert(person)
        }
        queueVoiceStore { _ = await $0.reject(entryID: entryID, person: person) }
        let renamed = current.renamingSpeakers(Dictionary(uniqueKeysWithValues: labels.map { ($0, restored) }))
        let edit = SpeakerAssignmentEdit(clear: labels)
        if renamed != current {
            applyTranscriptEdit(renamed, actionName: Self.notThemActionName, assignments: edit, undoable: false)
        } else {
            peopleController.applySpeakerAssignmentEdit(edit)
        }
        guard let label = labels.first else { return }
        registerUndoStep(actionName: Self.notThemActionName) { model in
            model.undoNotThem(person, mark: mark, in: entryID, label: label, restored: restored)
        }
    }

    private func undoNotThem(_ person: UUID, mark: NamedByVoice, in entryID: LibraryEntry.ID, label: String, restored: String) {
        guard selectedEntryID == entryID, let current = transcript, current.uniqueSpeakers.contains(restored),
              peopleController.speakerAssignments[restored] == nil, !peopleController.speakerAssignments.values.contains(person),
              !current.uniqueSpeakers.contains(label) else { return }
        editVoiceState(entryID) { state in
            state.rejected.remove(person)
            state.named[person] = mark
        }
        queueVoiceStore { store in
            await store.liftRejection(entryID: entryID, person: person)
            await store.markNamedByVoice(
                entryID: entryID, person: person, similarity: mark.similarity, previousSpeaker: mark.previousSpeaker,
                at: mark.date
            )
        }
        applyTranscriptEdit(
            current.renamingSpeaker(restored, to: label), actionName: Self.notThemActionName,
            assignments: SpeakerAssignmentEdit(assign: [label: person], clear: [restored]), undoable: false
        )
        registerUndoStep(actionName: Self.notThemActionName) { model in
            model.notThem(person, mark: mark, in: entryID)
        }
    }

    nonisolated static func freeSpeakerLabel(avoiding inUse: Set<String>) -> String {
        var number = 1
        while inUse.contains("Speaker \(number)") { number += 1 }
        return "Speaker \(number)"
    }

    // MARK: - People and entries

    func setVoiceRecognition(_ isOn: Bool, for person: UUID) async {
        if isOn { speakerVoices.peopleNotRecognized.remove(person) } else { speakerVoices.peopleNotRecognized.insert(person) }
        queueVoiceStore { await $0.setRecognition(isOn, for: person) }
        await refreshVoiceMirrors()
    }

    func forgetAllVoices() async {
        queueVoiceStore { await $0.forgetAll() }
        await refreshVoiceMirrors()
    }

    /// Forget This Voice: the person's samples go and recognition stays on, so a name given later teaches it again.
    func forgetVoice(of person: UUID) async {
        queueVoiceStore { store in
            for entryID in await store.samples(for: person).map(\.entryID) {
                await store.removeSample(entryID: entryID, person: person)
            }
        }
        await refreshVoiceMirrors()
    }

    func voicePersonDeleted(_ person: UUID) {
        for entryID in Array(speakerVoices.entryStates.keys) {
            editVoiceState(entryID) { state in
                state.named[person] = nil
                state.rejected.remove(person)
            }
        }
        speakerVoices.peopleNotRecognized.remove(person)
        forgetVoiceTraces(of: person)
        queueVoiceStore { await $0.removePerson(person) }
        Task { await refreshVoiceMirrors() }
    }

    func voicePeopleMerged(_ source: UUID, into target: UUID) {
        guard source != target else { return }
        for entryID in Array(speakerVoices.entryStates.keys) {
            editVoiceState(entryID) { state in
                if state.rejected.remove(source) != nil { state.rejected.insert(target) }
                if let mark = state.named.removeValue(forKey: source),
                   mark.similarity > state.named[target]?.similarity ?? -.infinity {
                    state.named[target] = mark
                }
                if state.rejected.contains(target) { state.named[target] = nil }
            }
        }
        for entryID in Array(speakerVoices.traces.keys) {
            guard let trace = speakerVoices.traces[entryID]?.removeValue(forKey: source) else { continue }
            if speakerVoices.traces[entryID]?[target] == nil { speakerVoices.traces[entryID]?[target] = trace }
        }
        speakerVoices.peopleNotRecognized.remove(source)
        queueVoiceStore { await $0.merge(source, into: target) }
        Task { await refreshVoiceMirrors() }
    }

    func voiceEntryPurged(_ entryID: LibraryEntry.ID) {
        speakerVoices.entryStates[entryID] = nil
        speakerVoices.traces[entryID] = nil
        queueVoiceStore { await $0.purge(entryID: entryID) }
        Task { await refreshVoiceMirrors() }
    }

    /// Once a launch, after its purge: drops what belongs to entries that are gone. Every bundle on disk counts, the
    /// recently deleted and the unreadable ones too, and nothing is dropped when the library can't be listed. Only
    /// entries the store knew before the listing can go, so one that lands meanwhile keeps what it gets.
    @discardableResult
    func pruneVoicesAtLaunch() -> Task<Void, Never> {
        Task { [weak self] in
            guard let self else { return }
            await launchPurgeTask?.value
            let known = await withVoiceStore { store in
                Set(await store.entryStates.keys).union(await store.voices.values.joined().map(\.entryID))
            }
            guard !known.isEmpty else { return }
            let libraryURL = library.libraryURL
            guard let onDisk = try? await OffMain.io(qos: .utility, { try Self.bundleIDs(in: libraryURL) }) else { return }
            let listed = await library.list() + library.listDeleted()
            let gone = known.subtracting(onDisk).subtracting(listed.map(\.id))
            guard !gone.isEmpty else { return }
            for entryID in gone {
                speakerVoices.entryStates[entryID] = nil
                speakerVoices.traces[entryID] = nil
            }
            await withVoiceStore { store in
                let held = Set(await store.entryStates.keys).union(await store.voices.values.joined().map(\.entryID))
                await store.prune(keeping: held.subtracting(gone))
            }
            await refreshVoiceMirrors()
        }
    }

    private nonisolated static func bundleIDs(in libraryURL: URL) throws -> Set<String> {
        let names = try FileManager.default.contentsOfDirectory(atPath: libraryURL.path)
        let suffix = ".parola"
        return Set(names.filter { $0.hasSuffix(suffix) }.map { String($0.dropLast(suffix.count)) })
    }

    // MARK: - Learn Voices from My Transcripts

    func learnVoicesFromLibrary() {
        let voices = speakerVoices
        guard settings.voiceRecognitionEnabled, voices.learnTask == nil else { return }
        let ids = libraryEntries.filter {
            Self.hasStoredAudio($0) && !$0.speakerAssignments.isEmpty && $0.manifest.conversationSpeakers == nil
        }.map(\.id)
        voices.learning = .running(done: 0, total: ids.count, learned: 0)
        if voices.modelUnavailable { voices.modelUnavailable = false }
        voices.learnTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            if await voiceModelReady() {
                await learnVoices(from: ids)
            } else {
                speakerVoices.learning = Task.isCancelled || !settings.voiceRecognitionEnabled ? .idle : .modelUnavailable
            }
            speakerVoices.learnTask = nil
        }
    }

    func cancelLearningVoices() {
        speakerVoices.learnTask?.cancel()
    }

    func awaitVoiceLearning() async {
        await speakerVoices.learnTask?.value
    }

    /// Whether a take or a dictation is using the Mac right now.
    private var voiceLearningShouldYield: Bool {
        recordingActive || dictationController.hasTakeInFlight
    }

    private func learnVoices(from ids: [LibraryEntry.ID]) async {
        var done = 0
        var learned = 0
        await speakerVoices.sampling.withBatch {
            for id in ids {
                while voiceLearningShouldYield, !Task.isCancelled {
                    try? await clock.sleep(for: .seconds(1), tolerance: nil)
                }
                guard !Task.isCancelled, settings.voiceRecognitionEnabled else { return }
                let reconcile = requestVoiceReconcile(id)
                learned += await withTaskCancellationHandler {
                    await reconcile.value
                } onCancel: {
                    reconcile.cancel()
                }
                done += 1
                speakerVoices.learning = .running(done: done, total: ids.count, learned: learned)
            }
        }
        let finished = !Task.isCancelled && settings.voiceRecognitionEnabled
        speakerVoices.learning = finished ? .finished(learned: learned) : .idle
        ParolaLog.info(.models, "learn voices ended", [.count: .int(learned), .completed: .int(done)])
    }
}
