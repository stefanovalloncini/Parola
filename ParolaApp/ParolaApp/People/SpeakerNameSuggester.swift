import Foundation
import ParolaCore

/// What name suggestions read and call on the rest of the app, each an existing member of `AppModel`.
@MainActor
protocol SpeakerNameSuggesterHost: AnyObject {
    // MARK: - Library
    var selectedEntryID: LibraryEntry.ID? { get }
    func libraryEntry(id: LibraryEntry.ID) -> LibraryEntry?
    func patchLibraryEntry(id: LibraryEntry.ID, _ edit: (inout ParolaDocument.Manifest) -> Void)
    // MARK: - Open entry
    var transcript: Transcript? { get }
    // MARK: - People
    var peopleController: PeopleController { get }
    var meetingMeLabel: String { get }
    // MARK: - AI
    var features: FeatureSet { get }
    var aiJobs: AIJobRegistry { get }
    func isAIAvailable(for task: LanguageModelTask) -> Bool
    func resolvedLanguageModelChoice(for task: LanguageModelTask) -> LanguageModelProviderChoice
    func languageModelIsLoaded(_ choice: LanguageModelProviderChoice) -> Bool
    func tokenBudget(for task: LanguageModelTask) -> TokenBudget
    func makeLanguageModel(
        choice: LanguageModelProviderChoice, task: LanguageModelTask, instructions: String?, keyStore: (any APIKeyStore)?, about transcript: Transcript?
    ) async throws -> any LanguageModel
}

extension AppModel: SpeakerNameSuggesterHost {}

/// A model call that gave no answer within the run's limit.
struct SpeakerNameNoAnswer: LocalizedError {
    var errorDescription: String? { String(localized: "No answer within a minute.") }
}

/// Names the conversation gives away for unnamed speakers: offered under each, applied only when the person presses Use.
@MainActor
@Observable
final class SpeakerNameSuggester {
    /// What a test puts in place of the finder, the wait between looks at the app's other AI work, and a call's limit.
    struct StandIns {
        var find: (@Sendable (SpeakerNameRequest, Reader, @escaping SpeakerNameFinder.Turn) async throws -> [SpeakerNameSuggestion])?
        var idleCheck: Duration = .milliseconds(500)
        var callLimit: Duration = .seconds(60)
    }

    /// The model a run reads with: Summary's, as it was when the run started, with its window.
    struct Reader: Sendable {
        let choice: LanguageModelProviderChoice
        let budget: TokenBudget
        let features: FeatureSet
        let makeModel: (@Sendable (String?) async throws -> any LanguageModel)?
    }

    /// What the last run asked for on an entry came to, when it found nothing to offer or failed.
    struct Note: Equatable {
        let entryID: LibraryEntry.ID
        let message: String
        let failed: Bool
    }

    /// The entries a run is reading now.
    private(set) var reading: Set<LibraryEntry.ID> = []
    private(set) var note: Note?
    /// The entries whose last run, asked to stay on this Mac, stopped before reading because Summary's model no longer did.
    @ObservationIgnored private(set) var stoppedOffThisMac: Set<LibraryEntry.ID> = []
    /// The open entry's suggestions that hold, by label, as the last settle found them.
    private(set) var shown: (entryID: LibraryEntry.ID, byLabel: [String: SpeakerNameSuggestion])?

    @ObservationIgnored private var onItsOwn: [LibraryEntry.ID: (serial: Int, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var onItsOwnTail: Task<Void, Never>?
    @ObservationIgnored private var askedRuns: [LibraryEntry.ID: (serial: Int, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var askedTail: Task<Void, Never>?
    @ObservationIgnored private var serial = 0
    /// Suggestions this launch took off an entry because they stopped holding, so an undo that makes them hold again brings them back.
    @ObservationIgnored private var setAside: [LibraryEntry.ID: [SpeakerNameSuggestion]] = [:]
    @ObservationIgnored private var settling: Task<Void, Never>?
    @ObservationIgnored private var writes: Task<Void, Never>?
    @ObservationIgnored private var writeSerials: [LibraryEntry.ID: Int] = [:]
    @ObservationIgnored private weak var host: (any SpeakerNameSuggesterHost)?

    private let library: LibraryStore
    private let settings: UserSettings
    private let clock: any Clock<Duration>
    private let standIns: StandIns

    init(library: LibraryStore, settings: UserSettings, clock: any Clock<Duration>, standIns: StandIns = StandIns()) {
        self.library = library
        self.settings = settings
        self.clock = clock
        self.standIns = standIns
    }

    func connect(to host: any SpeakerNameSuggesterHost) {
        precondition(self.host == nil, "name suggestions connect to their host once")
        self.host = host
    }

    // MARK: - What the People list shows

    /// The suggestion shown for a speaker of the open entry.
    func suggestion(for label: String) -> SpeakerNameSuggestion? {
        guard let host, let shown, shown.entryID == host.selectedEntryID else { return nil }
        return shown.byLabel[label]
    }

    var isReadingOpenEntry: Bool {
        guard let host, let entryID = host.selectedEntryID else { return false }
        return reading.contains(entryID)
    }

    var openEntryNote: Note? {
        guard let host, let note, note.entryID == host.selectedEntryID else { return nil }
        return note
    }

    /// Suggest Names is offered for the open entry while a speaker in it has no name and the Summary model can answer.
    var canSuggestForOpenEntry: Bool {
        guard let host, let entryID = host.selectedEntryID, !reading.contains(entryID),
              host.features.isEnabled(.ai), host.isAIAvailable(for: .summary) else { return false }
        let people = host.peopleController
        return !Self.unnamed(labels: people.transcriptSpeakers, map: people.speakerAssignments, meLabel: host.meetingMeLabel).isEmpty
    }

    /// The speakers that may take a name: the ones detection labelled that nobody named, never your own side of a meeting.
    nonisolated static func unnamed(labels: [String], map: [String: UUID], meLabel: String) -> Set<String> {
        Set(labels.filter {
            AppModel.isDetectedSpeakerLabel($0) && map[$0] == nil && $0 != meLabel && $0 != AppModel.meLabel()
        })
    }

    nonisolated static func unnamed(in transcript: Transcript, map: [String: UUID], meLabel: String) -> Set<String> {
        unnamed(labels: transcript.uniqueSpeakers, map: map, meLabel: meLabel)
    }

    /// The open entry's suggestion for a label, checked against the transcript as it is this moment.
    private func holding(for label: String, host: any SpeakerNameSuggesterHost) -> SpeakerNameSuggestion? {
        guard let entryID = host.selectedEntryID, let entry = host.libraryEntry(id: entryID), let transcript = host.transcript,
              let suggestion = entry.manifest.speakerNameSuggestions?.offered.first(where: { $0.label == label }) else { return nil }
        let unnamed = Self.unnamed(in: transcript, map: entry.speakerAssignments, meLabel: host.meetingMeLabel)
        return SpeakerNameCheck.holds(suggestion, in: transcript, unnamed: unnamed) ? suggestion : nil
    }

    // MARK: - Answering a suggestion

    /// Names the speaker as the suggestion says, through the same path as a name picked by hand, Undo included.
    func use(_ suggestion: SpeakerNameSuggestion) async {
        guard let host, let entryID = host.selectedEntryID, holding(for: suggestion.label, host: host) == suggestion else { return }
        let people = host.peopleController
        let guests = host.libraryEntry(id: entryID)?.speakerCandidates ?? []
        if let guest = SpeakerNameCheck.guest(for: suggestion, in: guests) {
            if let known = AppModel.person(for: guest, in: people.people) {
                await people.assignSpeaker(label: suggestion.label, to: known, email: guest.email)
            } else {
                await people.assignSpeaker(label: suggestion.label, toNewPersonNamed: guest.name, email: guest.email)
            }
        } else if let known = people.person(named: suggestion.name) {
            await people.assignSpeaker(label: suggestion.label, to: known)
        } else {
            await people.assignSpeaker(label: suggestion.label, toNewPersonNamed: suggestion.name)
        }
    }

    /// Takes the suggestion away for good on this entry.
    @discardableResult
    func dismiss(_ suggestion: SpeakerNameSuggestion) -> Task<Void, Never>? {
        guard let host, let entryID = host.selectedEntryID else { return nil }
        setAside[entryID]?.removeAll { $0.label == suggestion.label }
        if var byLabel = shown?.byLabel, shown?.entryID == entryID {
            byLabel[suggestion.label] = nil
            shown = (entryID, byLabel)
        }
        return edit(entryID) { kept in
            kept.offered.removeAll { $0.label == suggestion.label }
            guard !kept.isDismissed(label: suggestion.label, name: suggestion.name) else { return }
            kept.dismissed.append(DismissedSpeakerName(label: suggestion.label, name: suggestion.name))
        }
    }

    /// Speakers were detected again, so a name turned down for a label may be right for whoever has it now.
    func labelsGivenAnew(in entryID: LibraryEntry.ID) {
        guard host?.libraryEntry(id: entryID)?.manifest.speakerNameSuggestions?.dismissed.isEmpty == false else { return }
        edit(entryID) { $0.dismissed = [] }
    }

    // MARK: - Keeping up with the open entry

    /// The open entry's transcript or map moved: what stopped holding leaves it, and what an undo made hold again comes back.
    func openEntryChanged() {
        guard settling == nil else { return }
        settling = Task { [weak self] in
            self?.settle()
            self?.settling = nil
        }
    }

    /// Waits for the settle the last change asked for and the writes it made.
    func awaitSettled() async {
        await settling?.value
        await writes?.value
    }

    private func settle() {
        guard let host else { return }
        if let note, note.entryID != host.selectedEntryID { self.note = nil }
        guard let entryID = host.selectedEntryID, let transcript = host.transcript, let entry = host.libraryEntry(id: entryID) else {
            if shown != nil { shown = nil }
            return
        }
        let kept = entry.manifest.speakerNameSuggestions ?? SpeakerNameSuggestions()
        let aside = setAside[entryID] ?? []
        let unnamed = Self.unnamed(in: transcript, map: entry.speakerAssignments, meLabel: host.meetingMeLabel)
        let standing = kept.offered.filter { SpeakerNameCheck.holds($0, in: transcript, unnamed: unnamed) }
        let gone = kept.offered.filter { !standing.contains($0) }
        var back: [SpeakerNameSuggestion] = []
        for suggestion in aside where SpeakerNameCheck.holds(suggestion, in: transcript, unnamed: unnamed)
            && !kept.isDismissed(label: suggestion.label, name: suggestion.name)
            && !(standing + back).contains(where: { $0.label == suggestion.label || $0.name == suggestion.name }) {
            back.append(suggestion)
        }
        let offered = standing + back
        let byLabel = Dictionary(offered.map { ($0.label, $0) }, uniquingKeysWith: { first, _ in first })
        if shown?.entryID != entryID || shown?.byLabel != byLabel { shown = (entryID, byLabel) }
        guard !gone.isEmpty || !back.isEmpty else { return }
        setAside[entryID] = aside.filter { !back.contains($0) } + gone
        edit(entryID) { $0.offered = offered }
    }

    // MARK: - Runs

    /// A transcript landed: a run on its own is queued when the setting is on and the Summary model stays on this Mac.
    @discardableResult
    func transcriptLanded(in entryID: LibraryEntry.ID, transcript: Transcript) -> Task<Void, Never>? {
        guard let host, transcript.uniqueSpeakers.count >= 2, mayQueueOnItsOwn(host: host) else { return nil }
        onItsOwn.removeValue(forKey: entryID)?.task.cancel()
        serial &+= 1
        let mine = serial
        let earlier = onItsOwnTail
        let task = Task { [weak self] in
            await earlier?.value
            await self?.runOnItsOwn(in: entryID)
            if self?.onItsOwn[entryID]?.serial == mine { self?.onItsOwn[entryID] = nil }
        }
        onItsOwn[entryID] = (mine, task)
        onItsOwnTail = task
        return task
    }

    /// Suggest Names on the open entry, on whatever model Summary uses.
    @discardableResult
    func suggestNamesForOpenEntry() -> Task<Void, Never>? {
        guard canSuggestForOpenEntry, let entryID = host?.selectedEntryID else { return nil }
        return suggestNames(in: entryID)
    }

    /// Suggest Names on any entry. It goes ahead of the runs on their own, which give way while it reads. With `localOnly` it
    /// stops, and `stoppedOffThisMac` holds the entry, when Summary has moved to a model off this Mac by the time it reads.
    @discardableResult
    func suggestNames(in entryID: LibraryEntry.ID, localOnly: Bool = false) -> Task<Void, Never>? {
        guard host != nil, askedRuns[entryID] == nil else { return nil }
        stoppedOffThisMac.remove(entryID)
        onItsOwn.removeValue(forKey: entryID)?.task.cancel()
        serial &+= 1
        let mine = serial
        let earlier = askedTail
        let task = Task { [weak self] in
            await earlier?.value
            await self?.run(in: entryID, asked: true, localOnly: localOnly)
            if self?.askedRuns[entryID]?.serial == mine { self?.askedRuns[entryID] = nil }
        }
        askedRuns[entryID] = (mine, task)
        askedTail = task
        return task
    }

    /// Stops the run reading the open entry; nothing it found is kept.
    func stopReadingOpenEntry() {
        guard let host, let entryID = host.selectedEntryID else { return }
        onItsOwn.removeValue(forKey: entryID)?.task.cancel()
        askedRuns[entryID]?.task.cancel()
    }

    /// Whether Summary's model stays on this Mac, the only model a run on its own or the bridge may read with.
    func summaryModelStaysOnThisMac() -> Bool {
        guard let host else { return false }
        return !host.resolvedLanguageModelChoice(for: .summary).isRemote
    }

    /// Asked as the transcript lands, before the summary it starts has loaded a downloaded model.
    private func mayQueueOnItsOwn(host: any SpeakerNameSuggesterHost) -> Bool {
        settings.suggestsSpeakerNames && host.features.isEnabled(.ai) && host.isAIAvailable(for: .summary)
            && !host.resolvedLanguageModelChoice(for: .summary).isRemote
    }

    /// A downloaded model is read with only while it is already loaded: a run on its own never loads one.
    private func mayRunOnItsOwn(host: any SpeakerNameSuggesterHost) -> Bool {
        mayQueueOnItsOwn(host: host) && host.languageModelIsLoaded(host.resolvedLanguageModelChoice(for: .summary))
    }

    private func runOnItsOwn(in entryID: LibraryEntry.ID) async {
        await untilOthersIdle()
        guard !Task.isCancelled else { return }
        await run(in: entryID, asked: false, localOnly: true)
    }

    private struct Source {
        let transcript: Transcript
        let unnamed: Set<String>
        let guests: [SpeakerCandidate]
        let kept: SpeakerNameSuggestions
    }

    private func run(in entryID: LibraryEntry.ID, asked: Bool, localOnly: Bool) async {
        guard let host, let source = await source(of: entryID, host: host), !Task.isCancelled else { return }
        if !asked {
            guard mayRunOnItsOwn(host: host), source.transcript.uniqueSpeakers.count >= 2,
                  source.kept.readTranscript != SpeakerNameSuggestions.key(of: source.transcript) else { return }
        }
        guard !source.unnamed.isEmpty else {
            if asked { note = Note(entryID: entryID, message: String(localized: "Every speaker has a name."), failed: false) }
            return
        }
        let request = SpeakerNameRequest(
            transcript: source.transcript, unnamed: source.unnamed, guests: source.guests, dismissed: source.kept.dismissed
        )
        let reader = self.reader(host: host, transcript: source.transcript)
        guard !localOnly || !reader.choice.isRemote else {
            stoppedOffThisMac.insert(entryID)
            return
        }
        await read(request, with: reader, turn: asked ? limitedTurn() : givingWayTurn(), in: entryID, asked: asked)
    }

    /// Summary's model as it is now, built without counting its calls as the app's other AI work.
    private func reader(host: any SpeakerNameSuggesterHost, transcript: Transcript) -> Reader {
        let choice = host.resolvedLanguageModelChoice(for: .summary)
        var makeModel: (@Sendable (String?) async throws -> any LanguageModel)?
        if choice != .onDevice {
            makeModel = { [weak self] instructions in
                guard let self else { throw CancellationError() }
                return try await self.summaryModel(choice, instructions: instructions, about: transcript)
            }
        }
        return Reader(choice: choice, budget: host.tokenBudget(for: .summary), features: host.features, makeModel: makeModel)
    }

    private func summaryModel(
        _ choice: LanguageModelProviderChoice, instructions: String?, about transcript: Transcript
    ) async throws -> any LanguageModel {
        guard let host else { throw CancellationError() }
        return try await host.makeLanguageModel(choice: choice, task: .summary, instructions: instructions, keyStore: nil, about: transcript)
    }

    private func read(
        _ request: SpeakerNameRequest, with reader: Reader, turn: @escaping SpeakerNameFinder.Turn, in entryID: LibraryEntry.ID,
        asked: Bool
    ) async {
        reading.insert(entryID)
        defer { reading.remove(entryID) }
        if asked, note?.entryID == entryID { note = nil }
        do {
            let found = try await find(request, with: reader, turn: turn)
            try Task.checkCancellation()
            await land(found, in: entryID, read: request.transcript, asked: asked)
        } catch is CancellationError {
            return
        } catch {
            ParolaLog.notice(.ai, "speaker names not suggested", [.error: .error(error)])
            guard asked, !Task.isCancelled else { return }
            note = Note(
                entryID: entryID,
                message: String(localized: "Parola couldn't suggest names. \(FailureText.message(for: error))"),
                failed: true
            )
        }
    }

    private func find(
        _ request: SpeakerNameRequest, with reader: Reader, turn: @escaping SpeakerNameFinder.Turn
    ) async throws -> [SpeakerNameSuggestion] {
        if let find = standIns.find { return try await find(request, reader, turn) }
        let finder = reader.makeModel.map { SpeakerNameFinder(budget: reader.budget, features: reader.features, makeModel: $0) }
            ?? SpeakerNameFinder(budget: reader.budget, features: reader.features)
        return try await finder.suggestions(for: request, turn: turn)
    }

    /// What the run found joins what the entry keeps, both checked against the entry as it stands now.
    private func land(
        _ found: [SpeakerNameSuggestion], in entryID: LibraryEntry.ID, read transcript: Transcript, asked: Bool
    ) async {
        guard let host, let now = await source(of: entryID, host: host), !Task.isCancelled else { return }
        let holds = { (suggestion: SpeakerNameSuggestion) in
            SpeakerNameCheck.holds(suggestion, in: now.transcript, unnamed: now.unnamed)
                && !now.kept.isDismissed(label: suggestion.label, name: suggestion.name)
        }
        let offered = SpeakerNameCheck.merged(now.kept.offered.filter(holds), with: found.filter(holds), in: now.transcript)
        let key = SpeakerNameSuggestions.key(of: transcript)
        if asked, offered.isEmpty {
            note = Note(entryID: entryID, message: String(localized: "No names found in the conversation."), failed: false)
        }
        await edit(entryID) { kept in
            kept.offered = offered
            kept.readTranscript = key
        }.value
        if entryID == host.selectedEntryID { settle() }
    }

    private func source(of entryID: LibraryEntry.ID, host: any SpeakerNameSuggesterHost) async -> Source? {
        var entry = host.libraryEntry(id: entryID)
        var transcript = entryID == host.selectedEntryID ? host.transcript : nil
        if entry == nil || transcript == nil {
            guard let loaded = try? await library.load(entryID) else { return nil }
            entry = entry ?? loaded.entry
            transcript = transcript ?? loaded.document.transcript
        }
        guard let entry, entry.deletedAt == nil, let transcript else { return nil }
        return Source(
            transcript: transcript,
            unnamed: Self.unnamed(in: transcript, map: entry.speakerAssignments, meLabel: host.meetingMeLabel),
            guests: entry.speakerCandidates,
            kept: entry.manifest.speakerNameSuggestions ?? SpeakerNameSuggestions()
        )
    }

    // MARK: - Calls

    private func limitedTurn() -> SpeakerNameFinder.Turn {
        { [weak self] call in
            guard let self else { throw CancellationError() }
            return try await self.limited(call)
        }
    }

    private func givingWayTurn() -> SpeakerNameFinder.Turn {
        { [weak self] call in
            guard let self else { throw CancellationError() }
            return try await self.givingWay(call)
        }
    }

    /// A call that gives no answer within the limit ends the run as failed; one that ignores its cancellation is left behind.
    private func limited(_ call: @escaping @Sendable () async throws -> [SpeakerNameClaim]) async throws -> [SpeakerNameClaim] {
        let outcome = await AsyncTimeout.run(standIns.callLimit, clock: clock) { () -> Result<[SpeakerNameClaim], any Error> in
            do {
                return .success(try await call())
            } catch {
                return .failure(error)
            }
        }
        guard let outcome else { throw SpeakerNameNoAnswer() }
        return try outcome.get()
    }

    /// A run on its own calls the model only while the app's other AI work is idle; a call they interrupt is made again.
    private func givingWay(_ call: @escaping @Sendable () async throws -> [SpeakerNameClaim]) async throws -> [SpeakerNameClaim] {
        while true {
            await untilOthersIdle()
            try Task.checkCancellation()
            let answer = try await withThrowingTaskGroup(of: [SpeakerNameClaim]?.self) { group in
                group.addTask { [weak self] in
                    guard let self else { throw CancellationError() }
                    return try await self.limited(call)
                }
                group.addTask { [weak self] in
                    await self?.untilOthersBusy()
                    return nil
                }
                defer { group.cancelAll() }
                return try await group.next() ?? nil
            }
            if let answer { return answer }
        }
    }

    /// Every AI job of the app's own goes through the AI job registry; a Suggest Names run counts too.
    private var othersBusy: Bool {
        guard let host else { return false }
        return !askedRuns.isEmpty || !host.aiJobs.isIdle
    }

    private func untilOthersIdle() async {
        while othersBusy, !Task.isCancelled {
            try? await clock.sleep(for: standIns.idleCheck, tolerance: nil)
        }
    }

    private func untilOthersBusy() async {
        while !othersBusy, !Task.isCancelled {
            try? await clock.sleep(for: standIns.idleCheck, tolerance: nil)
        }
    }

    // MARK: - Writing

    /// One change to an entry's suggestions: to the list now, to the bundle next, in the order they were made.
    @discardableResult
    private func edit(
        _ entryID: LibraryEntry.ID, _ change: @escaping @Sendable (inout SpeakerNameSuggestions) -> Void
    ) -> Task<Void, Never> {
        host?.patchLibraryEntry(id: entryID) { manifest in
            var kept = manifest.speakerNameSuggestions ?? SpeakerNameSuggestions()
            change(&kept)
            manifest.speakerNameSuggestions = kept.isEmpty ? nil : kept
        }
        let earlier = writes
        let mine = (writeSerials[entryID] ?? 0) &+ 1
        writeSerials[entryID] = mine
        let task = Task { [weak self, library] in
            await earlier?.value
            do {
                let updated = try await library.mutateSpeakerNameSuggestions(for: entryID, change)
                guard let self, self.writeSerials[entryID] == mine else { return }
                self.host?.patchLibraryEntry(id: entryID) { $0.speakerNameSuggestions = updated.isEmpty ? nil : updated }
            } catch {
                ParolaLog.error(.library, "name suggestions not written", [.error: .error(error)])
            }
        }
        writes = task
        return task
    }
}
