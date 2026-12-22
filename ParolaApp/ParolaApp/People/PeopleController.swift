import Foundation
import SwiftUI
import UniformTypeIdentifiers
import ParolaCore

/// The label each entry carried for a person before a rename, so undoing it puts every entry back exactly.
@MainActor
final class PersonRenameLedger {
    var labels: [LibraryEntry.ID: String] = [:]
}

/// What a delete took away, filled in as it runs, for its undo to put back: the person, their map keys, their voice.
@MainActor
final class DeletedPerson {
    let id: UUID
    var person: Person?
    var position = 0
    var photo: Data?
    var labels: [LibraryEntry.ID: [String]] = [:]
    var voice: [VoiceSample] = []
    var voiceOff = false

    init(id: UUID) {
        self.id = id
    }
}

/// Keys to set or drop in an entry's speaker map. Edits travel as a transform, never as a whole
/// map read somewhere else, so two assignments in flight can't drop each other's key.
struct SpeakerAssignmentEdit: Equatable, Sendable {
    var assign: [String: UUID] = [:]
    var clear: [String] = []

    var isEmpty: Bool { assign.isEmpty && clear.isEmpty }

    func apply(to map: inout [String: UUID]) {
        for key in clear { map.removeValue(forKey: key) }
        for (key, id) in assign { map[key] = id }
    }

    /// What puts `map` back the way it was, so undo and redo both re-key it.
    func inverse(of map: [String: UUID]) -> SpeakerAssignmentEdit {
        var undo = SpeakerAssignmentEdit()
        for key in Set(assign.keys).union(clear) {
            if let previous = map[key] { undo.assign[key] = previous } else { undo.clear.append(key) }
        }
        return undo
    }
}

/// What the people code reads and calls on the rest of the app, each an existing member of `AppModel`.
@MainActor
protocol PeopleHost: AnyObject {
    // MARK: - Library
    var selectedEntryID: LibraryEntry.ID? { get }
    var selectedEntrySpeakerAssignments: [String: UUID] { get }
    var libraryEntries: [LibraryEntry] { get }
    var personFilter: UUID? { get set }
    func patchLibraryEntry(id: LibraryEntry.ID, _ edit: (inout ParolaDocument.Manifest) -> Void)
    // MARK: - Open entry
    var transcript: Transcript? { get }
    var smartChapters: [Chapter] { get }
    func applyTranscriptEdit(
        _ new: Transcript,
        actionName: String,
        textChanged: Bool,
        favorites: (old: Set<Int>, new: Set<Int>)?,
        notes: (old: [Int: String], new: [Int: String])?,
        assignments: SpeakerAssignmentEdit?,
        undoable: Bool
    )
    @discardableResult
    func applySegmentSpeaker(_ name: String?, toSegmentIDs ids: Set<TranscriptSegment.ID>, recording person: Person?) -> String?
    func registerUndoStep(actionName: String, target: AnyObject?, _ revert: @escaping @MainActor @Sendable (AppModel) -> Void)
    // MARK: - Export
    var exportNotice: ExportNotice? { get set }
    // MARK: - Speaker voices
    @discardableResult
    func withVoiceStore<T: Sendable>(_ work: @escaping @Sendable (SpeakerVoiceStore) async -> T) async -> T
    func refreshVoiceMirrors() async
    func voiceMapChanged(_ entryID: LibraryEntry.ID)
    func voicePeopleMerged(_ source: UUID, into target: UUID)
    func voicePersonDeleted(_ person: UUID)
}

extension AppModel: PeopleHost {}

/// The people directory and who is "me", speakers of the open transcript assigned to people, renames, merges and deletes with undo, photos, and the People sheet.
@MainActor
@Observable
final class PeopleController {
    /// What a test runs inside the queued work: before a rename's cascade, after a speaker-map write, after a new person's record.
    struct StandIns {
        var personRenameCascadeHook: (@MainActor () async -> Void)?
        var speakerAssignmentWriteHook: (@MainActor () async -> Void)?
        var newPersonRecordedHook: (@MainActor () async -> Void)?
        var nameSuggestions = SpeakerNameSuggester.StandIns()
    }

    var showingPeopleSheet: Bool = false {
        didSet { if !showingPeopleSheet { peopleSheetRequest = nil } }
    }
    /// What the directory asks first when it opens: set from a sidebar person's menu, taken by the sheet.
    var peopleSheetRequest: PeopleSheetRequest?
    /// The people directory, mirrored from the store so views read it without awaiting the actor.
    var people: [Person] = [] {
        didSet { rebuildPeopleOrder() }
    }
    /// The directory in the order every list shows it: most assigned, then most recently used.
    private(set) var peopleByUse: [Person] = []
    @ObservationIgnored private var peopleByName: [Person] = []
    /// Each person's photo, read from the store at launch and kept in step by the edits that change one.
    private(set) var personPhotos: [UUID: NSImage] = [:]
    #if DEBUG
    @ObservationIgnored private(set) var peopleOrderBuilds = 0
    #endif
    /// How many speaker labels across the library stand for each person. Read off the maps, so an assignment an undo takes back stops counting.
    private var personUsageCounts: [UUID: Int] = [:] {
        didSet { rebuildPeopleOrder() }
    }
    /// How many transcripts stand for each person, for the sidebar's badges.
    private var personTranscriptCounts: [UUID: Int] = [:]
    private(set) var transcriptSpeakers: [String] = []
    /// The speaker-map writes in flight, kept in order so the bundle never sees them out of turn.
    @ObservationIgnored private var speakerAssignmentWriteTask: Task<Void, Never>?
    /// The person renames in flight, run in order so a quick undo and redo never interleave their rewrites.
    @ObservationIgnored private(set) var personRenameTask: Task<Void, Never>?
    /// The newest speaker-map write queued per entry; an older write that lands after it must not patch the list.
    @ObservationIgnored private var speakerAssignmentWriteSerials: [LibraryEntry.ID: Int] = [:]
    @ObservationIgnored private weak var host: (any PeopleHost)?

    @ObservationIgnored let peopleStore: PeopleStore
    @ObservationIgnored let nameSuggester: SpeakerNameSuggester
    private let library: LibraryStore
    private let filePicker: FilePicker
    private let playback: TranscriptPlayback
    private let personRenameCascadeHook: (@MainActor () async -> Void)?
    private let speakerAssignmentWriteHook: (@MainActor () async -> Void)?
    private let newPersonRecordedHook: (@MainActor () async -> Void)?

    init(
        peopleStore: PeopleStore, library: LibraryStore, filePicker: FilePicker, playback: TranscriptPlayback,
        nameSuggester: SpeakerNameSuggester, standIns: StandIns = StandIns()
    ) {
        self.peopleStore = peopleStore
        self.nameSuggester = nameSuggester
        self.library = library
        self.filePicker = filePicker
        self.playback = playback
        self.personRenameCascadeHook = standIns.personRenameCascadeHook
        self.speakerAssignmentWriteHook = standIns.speakerAssignmentWriteHook
        self.newPersonRecordedHook = standIns.newPersonRecordedHook
    }

    static func make(
        for bootstrap: AppBootstrap, library: LibraryStore, playback: TranscriptPlayback, settings: UserSettings
    ) -> PeopleController {
        let standIns = bootstrap.peopleStandIns ?? StandIns()
        return PeopleController(
            // A --library override (tests, sandbox) must keep people suggestions out of the real store too.
            peopleStore: PeopleStore(
                storageURL: bootstrap.library.map { $0.appendingPathComponent("People.json") }
                    ?? PeopleStore.defaultStorageURL
            ),
            library: library, filePicker: bootstrap.filePicker, playback: playback,
            nameSuggester: SpeakerNameSuggester(
                library: library, settings: settings, clock: bootstrap.clock, standIns: standIns.nameSuggestions
            ),
            standIns: standIns
        )
    }

    func connect(to host: any PeopleHost) {
        precondition(self.host == nil, "people connect to their host once")
        self.host = host
    }

    func openTranscriptChanged(_ transcript: Transcript?) {
        let speakers = transcript?.uniqueSpeakers ?? []
        if speakers != transcriptSpeakers { transcriptSpeakers = speakers }
        nameSuggester.openEntryChanged()
    }

    func libraryEntriesChanged(_ libraryEntries: [LibraryEntry]) {
        nameSuggester.openEntryChanged()
        let counts = Self.personUsageCounts(in: libraryEntries)
        if counts != personUsageCounts { personUsageCounts = counts }
        let transcripts = Self.personTranscriptCounts(in: libraryEntries)
        if transcripts != personTranscriptCounts { personTranscriptCounts = transcripts }
    }

    private func rebuildPeopleOrder() {
        #if DEBUG
        peopleOrderBuilds &+= 1
        #endif
        let counts = personUsageCounts
        let byUse = people.sorted {
            let left = counts[$0.id] ?? 0
            let right = counts[$1.id] ?? 0
            return left == right ? $0.lastUsedAt > $1.lastUsedAt : left > right
        }
        if byUse != peopleByUse { peopleByUse = byUse }
        peopleByName = people.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

extension PeopleController {

    // MARK: - The directory

    /// Mirrors the store into `people`. Awaited by every mutation, so a caller that returns has
    /// the directory the store holds.
    func refreshPeople() async {
        let stored = await peopleStore.people
        if stored != people { people = stored }
    }

    func person(id: UUID) -> Person? {
        people.first { $0.id == id }
    }

    /// The person marked "This Is Me"; the mark is kept in People.json, with the people themselves.
    var mePerson: Person? {
        people.first(where: \.isMe)
    }

    func setMePerson(_ id: UUID?) async {
        await peopleStore.markAsMe(id)
        await refreshPeople()
    }

    /// A transcript whose "Me" took your name stands for you in its entry, as a speaker you assigned would.
    func assignMePerson(in entryID: LibraryEntry.ID, transcript: Transcript) {
        guard let edit = meAssignment(in: transcript) else { return }
        assignSpeakers(edit, in: entryID)
    }

    /// An edit to an entry that need not be open, as a landing makes it.
    func assignSpeakers(_ edit: SpeakerAssignmentEdit, in entryID: LibraryEntry.ID) {
        guard let host else { return }
        guard !edit.isEmpty else { return }
        host.patchLibraryEntry(id: entryID) { edit.apply(to: &$0.speakerAssignments) }
        scheduleAssignmentWrite(for: entryID) { edit.apply(to: &$0) }
    }

    func meAssignment(in transcript: Transcript) -> SpeakerAssignmentEdit? {
        guard let me = mePerson, transcript.segments.contains(where: { $0.speaker == me.name }) else { return nil }
        return SpeakerAssignmentEdit(assign: [me.name: me.id])
    }

    /// The person under a name, matched the way the store matches it.
    func person(named name: String) -> Person? {
        let key = Person.normalizedName(name)
        guard !key.isEmpty else { return nil }
        return people.first { Person.normalizedName($0.name) == key }
    }

    /// The labels that stand for this person right now, rather than every assignment ever made.
    func usageCount(of person: Person) -> Int {
        personUsageCounts[person.id] ?? 0
    }

    /// The transcripts that stand for this person, the number their own page counts.
    func transcriptCount(of person: Person) -> Int {
        personTranscriptCounts[person.id] ?? 0
    }

    private static func personTranscriptCounts(in entries: [LibraryEntry]) -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for entry in entries {
            for id in entry.personIDs { counts[id, default: 0] += 1 }
        }
        return counts
    }

    /// Opens the directory with the rename or the delete already asked, for a person picked outside it.
    func managePerson(_ request: PeopleSheetRequest) {
        peopleSheetRequest = request
        showingPeopleSheet = true
    }

    private static func personUsageCounts(in entries: [LibraryEntry]) -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for entry in entries {
            for id in entry.speakerAssignments.values { counts[id, default: 0] += 1 }
        }
        return counts
    }

    func mostUsedPeople(limit: Int) -> [Person] {
        Array(peopleByUse.prefix(limit))
    }

    /// A people menu's first `limit` by use, and everyone past them by name, so no one drops off a long directory.
    func personMenuChoices(excluding names: Set<String> = [], limit: Int) -> (top: [Person], more: [Person]) {
        let top = Array(peopleByUse.lazy.filter { !names.contains($0.name) }.prefix(limit))
        let topIDs = Set(top.map(\.id))
        let more = peopleByName.filter { !names.contains($0.name) && !topIDs.contains($0.id) }
        return (top, more)
    }

    /// A segment's speaker menu: this transcript's speakers, then the people who aren't one of them.
    func segmentSpeakerChoices(peopleLimit: Int) -> (speakers: [String], people: (top: [Person], more: [Person])) {
        let speakers = transcriptSpeakers
        return (speakers, personMenuChoices(excluding: Set(speakers), limit: peopleLimit))
    }

    /// The open entry's speaker map. A transcript that isn't in the library carries none.
    var speakerAssignments: [String: UUID] {
        guard let host else { return [:] }
        return host.selectedEntrySpeakerAssignments
    }

    func person(forSpeaker label: String) -> Person? {
        guard let id = speakerAssignments[label] else { return nil }
        return person(id: id)
    }

    /// The one lookup every speaker-colour surface shares — the filter chip, the card, the heading, the inspector.
    func speakerColor(for label: String) -> Color {
        DS.speakerColor(for: label, colorIndex: speakerColorIndices[label])
    }

    /// `speakerColor` as the theme colour a speaker's circle derives its fills from.
    func speakerTint(for label: String) -> ThemeColor {
        DS.speakerTint(for: label, colorIndex: speakerColorIndices[label])
    }

    /// The colour each speaker label wears: the person's when it has one, else the first free slot in contrast order.
    var speakerColorIndices: [String: Int] {
        var assigned: [String: Int] = [:]
        for (label, id) in speakerAssignments {
            guard let person = person(id: id) else { continue }
            assigned[label] = person.colorIndex
        }
        return SpeakerColorSlots.indices(labels: transcriptSpeakers, assigned: assigned)
    }

    /// How many segments carry each speaker label, in the order the labels first appear.
    var speakerSegmentCounts: [(label: String, count: Int)] {
        guard let host else { return [] }
        guard let transcript = host.transcript else { return [] }
        var counts: [String: Int] = [:]
        for segment in transcript.segments {
            guard let speaker = segment.speaker, !speaker.isEmpty else { continue }
            counts[speaker, default: 0] += 1
        }
        return transcriptSpeakers.map { (label: $0, count: counts[$0] ?? 0) }
    }

    func entries(withPerson id: UUID) -> [LibraryEntry] {
        guard let host else { return [] }
        return host.libraryEntries.filter { $0.personIDs.contains(id) }
    }

    // MARK: - Assigning a speaker

    /// The open transcript's turns under one label.
    func speakerTurns(of label: String) -> SpeakerTurns {
        SpeakerTurns(of: label, in: host?.transcript?.segments ?? [], chapters: host?.smartChapters ?? [])
    }

    /// The one way a speaker label becomes a person: every segment (and word) carrying the label
    /// takes the person's name, and the open entry records whose name it now is.
    /// With `turnAt`, only the turn that shows that line does, and the label keeps its other turns.
    func assignSpeaker(label: String, to person: Person, email: String? = nil, turnAt line: TranscriptSegment.ID? = nil) async {
        guard let host else { return }
        let turn = line.map { speakerTurns(of: label).lines(at: $0) }
        guard applyAssignment(label: label, turn: turn, to: person, host: host) else { return }
        _ = await peopleStore.recordUsage(name: person.name, email: email)
        await refreshPeople()
        await awaitSpeakerAssignmentWrites()
    }

    /// Creates the person (or reuses one already under that name) and assigns the label, or its one turn, to them.
    /// Creating them is the use that gets counted, so the assignment adds none of its own.
    func assignSpeaker(
        label: String, toNewPersonNamed name: String, email: String? = nil, turnAt line: TranscriptSegment.ID? = nil
    ) async {
        guard let host else { return }
        let personName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !personName.isEmpty else { return }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let turn = line.map { speakerTurns(of: label).lines(at: $0) }
        guard turn?.isEmpty != true else { return }
        let isNamed: (TranscriptSegment) -> Bool = { turn?.contains($0.id) ?? ($0.speaker == trimmed) }
        let target = NamingTarget(host, isNamed)
        let person = await peopleStore.recordUsage(name: personName, email: email)
        await refreshPeople()
        await newPersonRecordedHook?()
        guard NamingTarget(host, isNamed) == target else { return }
        applyAssignment(label: label, turn: turn, to: person, host: host)
        await awaitSpeakerAssignmentWrites()
    }

    /// This Is Me on a speaker: they become the person marked as you. With nobody marked, the person they stand for takes the
    /// mark; one turn, or a speaker who is nobody yet, takes your name from this Mac's account and the mark with it.
    func assignSpeakerToMe(
        label: String, turnAt line: TranscriptSegment.ID? = nil, accountName: String = NSFullUserName()
    ) async {
        if let me = mePerson {
            await assignSpeaker(label: label, to: me, turnAt: line)
        } else if line == nil, let person = person(forSpeaker: label) {
            await setMePerson(person.id)
        } else {
            await assignSpeaker(label: label, toNewPersonNamed: accountName, turnAt: line)
            if let me = person(named: accountName) { await setMePerson(me.id) }
        }
    }

    /// Names one segment's speaker and makes a person of that name. The submenu's plain picks go
    /// through ``assignSpeaker(_:toSegmentID:)`` instead, which mints nobody.
    func assignSegment(_ id: TranscriptSegment.ID, toNewPersonNamed name: String) async {
        guard let host else { return }
        let personName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !personName.isEmpty else { return }
        let target = NamingTarget(host) { $0.id == id }
        let person = await peopleStore.recordUsage(name: personName)
        await refreshPeople()
        await newPersonRecordedHook?()
        guard NamingTarget(host, { $0.id == id }) == target else { return }
        host.applySegmentSpeaker(person.name, toSegmentIDs: [id], recording: person)
        await awaitSpeakerAssignmentWrites()
    }

    @discardableResult
    private func applyAssignment(
        label: String, turn: Set<TranscriptSegment.ID>?, to person: Person, host: any PeopleHost
    ) -> Bool {
        if let turn { return host.applySegmentSpeaker(person.name, toSegmentIDs: turn, recording: person) != nil }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let current = host.transcript else { return false }
        guard trimmed != person.name || speakerAssignments[person.name] != person.id else { return false }
        let edit = SpeakerAssignmentEdit(
            assign: [person.name: person.id],
            clear: trimmed == person.name ? [] : [trimmed]
        )
        let renamed = current.renamingSpeaker(trimmed, to: person.name)
        if renamed != current {
            host.applyTranscriptEdit(
                renamed, actionName: String(localized: "Assign Speaker"), textChanged: true, favorites: nil, notes: nil,
                assignments: edit, undoable: true
            )
        } else {
            applySpeakerAssignmentEdit(edit)
        }
        return true
    }

    /// Whether ``renameSpeakerLabel(_:to:)`` would do anything, so a sheet that changed nothing
    /// leaves no empty undo step behind.
    func renamesSomething(_ label: String, to newName: String) -> Bool {
        guard let host else { return false }
        let from = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !from.isEmpty, !to.isEmpty, from != to else { return false }
        return host.transcript?.uniqueSpeakers.contains(from) ?? false
    }

    /// The one way a speaker label's text changes: the segments and the entry's map move together, inside the same undo step.
    func renameSpeakerLabel(_ label: String, to newName: String) {
        guard let host else { return }
        let from = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !from.isEmpty, !to.isEmpty, from != to, let current = host.transcript else { return }
        var edit: SpeakerAssignmentEdit?
        var used: Person?
        if let assigned = speakerAssignments[from] {
            // A label that already stands for someone keeps pointing at them under its new text.
            edit = SpeakerAssignmentEdit(assign: [to: assigned], clear: [from])
        } else if let existing = person(named: to) {
            // Renaming a label to someone the directory knows is an assignment under another name.
            edit = SpeakerAssignmentEdit(assign: [to: existing.id], clear: [from])
            used = existing
        }
        let renamed = current.renamingSpeaker(from, to: to)
        guard renamed != current else { return }
        host.applyTranscriptEdit(
            renamed, actionName: String(localized: "Rename Speaker"), textChanged: true, favorites: nil, notes: nil,
            assignments: edit, undoable: true
        )
        guard let used else { return }
        Task { [peopleStore] in
            // The stored spelling, not the typed one: counting a use must not rename the person.
            _ = await peopleStore.recordUsage(name: used.name)
            await refreshPeople()
        }
    }

    /// The Speakers sheet's bulk rename. One simultaneous pass, so a pair like
    /// `["Speaker 1": "Speaker 2", "Speaker 2": "Anna"]` cannot collapse both speakers into Anna:
    /// every segment's new label is read from the label it carried before the pass.
    func applySpeakerRenames(_ renames: [String: String]) {
        guard let host else { return }
        var targets: [String: String] = [:]
        for (from, to) in renames where renamesSomething(from, to: to) {
            targets[from.trimmingCharacters(in: .whitespacesAndNewlines)] =
                to.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !targets.isEmpty, let current = host.transcript else { return }
        var edit = SpeakerAssignmentEdit()
        var reused: [Person] = []
        for (from, to) in targets {
            if let assigned = speakerAssignments[from] {
                edit.assign[to] = assigned
            } else if let existing = person(named: to) {
                edit.assign[to] = existing.id
                reused.append(existing)
            }
            edit.clear.append(from)
        }
        let renamed = current.renamingSpeakers(targets)
        guard renamed != current else { return }
        host.applyTranscriptEdit(
            renamed,
            actionName: String(localized: "Rename Speaker"),
            textChanged: true, favorites: nil, notes: nil,
            assignments: edit.isEmpty ? nil : edit,
            undoable: true
        )
        guard !reused.isEmpty else { return }
        Task { [peopleStore] in
            // The stored spelling, not the typed one: counting a use must not rename the person.
            for person in reused { _ = await peopleStore.recordUsage(name: person.name) }
            await refreshPeople()
        }
    }

    /// Drops the speaker from every segment carrying the label, and the label from the map.
    /// With `turnAt`, only the turn that shows that line loses its speaker.
    func clearSpeaker(label: String, turnAt line: TranscriptSegment.ID? = nil) async {
        guard let host else { return }
        if let line {
            host.applySegmentSpeaker(nil, toSegmentIDs: speakerTurns(of: label).lines(at: line), recording: nil)
            return
        }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var updated = host.transcript else { return }
        var changed = false
        for index in updated.segments.indices where updated.segments[index].speaker == trimmed {
            updated.segments[index].speaker = nil
            if var words = updated.segments[index].words {
                for wordIndex in words.indices { words[wordIndex].speaker = nil }
                updated.segments[index].words = words
            }
            changed = true
        }
        guard changed else { return }
        host.applyTranscriptEdit(
            updated,
            actionName: String(localized: "Clear Speaker"),
            textChanged: true, favorites: nil, notes: nil,
            assignments: SpeakerAssignmentEdit(clear: [trimmed]),
            undoable: true
        )
        await awaitSpeakerAssignmentWrites()
    }

    /// Takes the person off a label and leaves the label on its segments, as one undo step.
    func unassignSpeaker(label: String) async {
        guard let host else { return }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard speakerAssignments[trimmed] != nil else { return }
        applyAssignmentEditWithUndo(SpeakerAssignmentEdit(clear: [trimmed]), actionName: String(localized: "Unassign Speaker"), host: host)
        await awaitSpeakerAssignmentWrites()
    }

    private func applyAssignmentEditWithUndo(_ edit: SpeakerAssignmentEdit, actionName: String, host: any PeopleHost) {
        let inverse = edit.inverse(of: speakerAssignments)
        let entryID = host.selectedEntryID
        applySpeakerAssignmentEdit(edit)
        host.registerUndoStep(actionName: actionName, target: nil) { [weak self] model in
            guard model.selectedEntryID == entryID else { return }
            self?.applyAssignmentEditWithUndo(inverse, actionName: actionName, host: model)
        }
    }

    /// Applies one edit to the open entry: to the cached map now, to the bundle next.
    func applySpeakerAssignmentEdit(_ edit: SpeakerAssignmentEdit) {
        guard let host else { return }
        guard !edit.isEmpty, let id = host.selectedEntryID else { return }
        host.patchLibraryEntry(id: id) { edit.apply(to: &$0.speakerAssignments) }
        scheduleAssignmentWrite(for: id) { edit.apply(to: &$0) }
    }

    // MARK: - The directory's own edits

    func addPerson(named name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, await peopleStore.person(named: trimmed) == nil else { return }
        _ = await peopleStore.recordUsage(name: trimmed)
        await refreshPeople()
    }

    /// Renames a person in every entry that names them, as one undo step; folding into someone else's name has none, like a merge.
    func renamePerson(_ id: UUID, to newName: String) async {
        guard let host else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let previous = person(id: id)?.name, previous != trimmed else { return }
        if let holder = person(named: trimmed), holder.id != id {
            queuePersonRename {
                let targets = self.entries(withPerson: id)
                guard let renamed = await self.peopleStore.rename(id, to: trimmed) else { return }
                host.voicePeopleMerged(id, into: renamed.id)
                await self.refreshPeople()
                await self.refreshPersonPhotos()
                await self.rewriteEntries(targets, from: id, toName: renamed.name, keeping: renamed.id, host: host)
            }
        } else {
            stepPersonRename(id, ledger: PersonRenameLedger(), target: trimmed, inverseTarget: previous, restore: false, host: host)
        }
        await personRenameTask?.value
    }

    /// Renames the open transcript and registers the undo step before any await, so undo stays in order with the edits around it.
    private func stepPersonRename(
        _ id: UUID, ledger: PersonRenameLedger, target: String, inverseTarget: String, restore: Bool, host: any PeopleHost
    ) {
        if let holder = person(named: target), holder.id != id { return }
        host.registerUndoStep(actionName: String(localized: "Rename Person"), target: nil) { [weak self] model in
            self?.stepPersonRename(id, ledger: ledger, target: inverseTarget, inverseTarget: target, restore: !restore, host: model)
        }
        let openID = host.selectedEntryID
        if let openID, let old = relabelOpenTranscript(of: id, to: { restore ? (ledger.labels[openID] ?? target) : target }, host: host),
           !restore, ledger.labels[openID] == nil {
            ledger.labels[openID] = old
        }
        queuePersonRename { [self] in
            await personRenameCascadeHook?()
            if let holder = await peopleStore.person(named: target), holder.id != id { return }
            guard await peopleStore.rename(id, to: target) != nil else { return }
            await refreshPeople()
            for entry in entries(withPerson: id) {
                let oldNames = entry.speakerAssignments.filter { $0.value == id }.map(\.key).sorted()
                guard let first = oldNames.first else { continue }
                if !restore, ledger.labels[entry.id] == nil { ledger.labels[entry.id] = first }
                let label = restore ? (ledger.labels[entry.id] ?? target) : target
                if entry.id == host.selectedEntryID {
                    relabelOpenTranscript(of: id, to: { label }, host: host)
                    await awaitSpeakerAssignmentWrites()
                    continue
                }
                let renames = oldNames.filter { $0 != label }
                if !renames.isEmpty {
                    do {
                        try await library.mutateTranscript(for: entry.id) { stored in
                            for name in renames { stored = stored.renamingSpeaker(name, to: label) }
                        }
                    } catch {
                        ParolaLog.error(.library, "person rename not written", Self.entryFields(entry.id, error))
                        continue
                    }
                }
                await mutateAssignments(for: entry.id) { map in
                    map = map.filter { $0.value != id }
                    map[label] = id
                }
            }
        }
    }

    /// Gives the open transcript's labels for this person one new label, now. Returns the label it carried before.
    @discardableResult
    private func relabelOpenTranscript(of personID: UUID, to newLabel: () -> String, host: any PeopleHost) -> String? {
        let oldNames = speakerAssignments.filter { $0.value == personID }.map(\.key).sorted()
        guard let first = oldNames.first, let current = host.transcript else { return nil }
        let label = newLabel()
        let renames = oldNames.filter { $0 != label }
        var updated = current
        for name in renames { updated = updated.renamingSpeaker(name, to: label) }
        let edit = SpeakerAssignmentEdit(assign: [label: personID], clear: renames)
        if updated != current {
            host.applyTranscriptEdit(
                updated, actionName: String(localized: "Rename Person"), textChanged: true, favorites: nil, notes: nil,
                assignments: edit, undoable: false
            )
        } else {
            applySpeakerAssignmentEdit(edit)
        }
        return first
    }

    private func queuePersonRename(_ work: @escaping @MainActor () async -> Void) {
        let earlier = personRenameTask
        personRenameTask = Task {
            await earlier?.value
            await work()
        }
    }

    /// Folds one person into another, rewriting the source's name to the target's everywhere.
    func mergePerson(_ source: UUID, into target: UUID) async {
        guard let host else { return }
        guard source != target, person(id: source) != nil, person(id: target) != nil else { return }
        let targets = entries(withPerson: source)
        guard let merged = await peopleStore.merge(source, into: target) else { return }
        host.voicePeopleMerged(source, into: merged.id)
        await refreshPeople()
        await refreshPersonPhotos()
        await rewriteEntries(targets, from: source, toName: merged.name, keeping: merged.id, host: host)
    }

    /// Forgets a person as one undo step; the names already written into the transcripts stay, only the map keys go.
    func deletePerson(_ id: UUID) async {
        guard let host else { return }
        guard person(id: id) != nil else { return }
        stepPersonDeletion(DeletedPerson(id: id), restore: false, host: host)
        await personRenameTask?.value
    }

    private func stepPersonDeletion(_ deleted: DeletedPerson, restore: Bool, host: any PeopleHost) {
        host.registerUndoStep(actionName: String(localized: "Delete Person"), target: nil) { [weak self] model in
            self?.stepPersonDeletion(deleted, restore: !restore, host: model)
        }
        queuePersonRename { [self] in
            if restore { await putBack(deleted, host: host) } else { await takeAway(deleted, host: host) }
        }
    }

    private func takeAway(_ deleted: DeletedPerson, host: any PeopleHost) async {
        let id = deleted.id
        let stored = await peopleStore.people
        guard let position = stored.firstIndex(where: { $0.id == id }) else { return }
        let targets = entries(withPerson: id)
        let voice = await host.withVoiceStore { store in (await store.samples(for: id), !(await store.recognizes(id))) }
        let photo = await peopleStore.photo(for: id)
        guard await peopleStore.delete(id) else { return }
        deleted.person = stored[position]
        deleted.position = position
        deleted.photo = photo
        personPhotos[id] = nil
        deleted.labels = Dictionary(uniqueKeysWithValues: targets.map { entry in
            (entry.id, entry.speakerAssignments.filter { $0.value == id }.map(\.key))
        })
        (deleted.voice, deleted.voiceOff) = voice
        host.voicePersonDeleted(id)
        if host.personFilter == id { host.personFilter = nil }
        await refreshPeople()
        for entry in targets {
            await mutateAssignments(for: entry.id) { map in
                map = map.filter { $0.value != id }
            }
        }
    }

    /// Recognition off goes back before the map does, so the map's reconcile learns nothing the person had refused.
    private func putBack(_ deleted: DeletedPerson, host: any PeopleHost) async {
        guard let person = deleted.person,
              await peopleStore.restore(person, at: deleted.position, photo: deleted.photo) else { return }
        await refreshPeople()
        if let photo = deleted.photo { personPhotos[person.id] = NSImage(data: photo) }
        let (voice, voiceOff) = (deleted.voice, deleted.voiceOff)
        if voiceOff || !voice.isEmpty {
            await host.withVoiceStore { store in
                if voiceOff { await store.setRecognition(false, for: person.id) }
                for sample in voice { await store.add(sample, for: person.id) }
            }
            await host.refreshVoiceMirrors()
        }
        for (entryID, labels) in deleted.labels {
            await mutateAssignments(for: entryID) { map in
                for label in labels where map[label] == nil { map[label] = person.id }
            }
        }
    }

    // MARK: - Photos

    func refreshPersonPhotos() async {
        let stored = await peopleStore.photos()
        personPhotos = stored.compactMapValues { NSImage(data: $0) }
    }

    func choosePersonPhoto(for id: UUID) async {
        guard let name = person(id: id)?.name else { return }
        let chosen = await filePicker.chooseInputFiles(
            allowedTypes: [.image], allowsMultiple: false, message: String(localized: "Choose a photo for \(name)")
        )
        guard let url = chosen.first else { return }
        await setPersonPhoto(from: url, for: id)
    }

    /// The first picture among files dropped on a person becomes their photo; false when none is a picture.
    @discardableResult
    func dropPersonPhoto(_ urls: [URL], for id: UUID) -> Bool {
        guard let url = urls.first(where: Self.isPicture) else { return false }
        Task { await setPersonPhoto(from: url, for: id) }
        return true
    }

    private nonisolated static func isPicture(_ url: URL) -> Bool {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: url.pathExtension)
        return type?.conforms(to: .image) == true
    }

    func setPersonPhoto(from url: URL, for id: UUID) async {
        guard let data = try? await OffMain.io({ try Data(contentsOf: url) }),
              let stored = await peopleStore.setPhoto(data, for: id) else { return }
        personPhotos[id] = NSImage(data: stored)
    }

    func removePersonPhoto(for id: UUID) async {
        await peopleStore.removePhoto(for: id)
        personPhotos[id] = nil
    }

    // MARK: - Cascades

    /// Rewrites one person's name across the entries that stand for them, one entry at a time.
    /// A failure is logged and the loop moves on; there is no progress UI.
    private func rewriteEntries(
        _ entries: [LibraryEntry],
        from personID: UUID,
        toName newName: String,
        keeping survivor: UUID,
        host: any PeopleHost
    ) async {
        for entry in entries {
            let oldNames = entry.speakerAssignments.filter { $0.value == personID }.map(\.key)
            let renames = oldNames.filter { $0 != newName }
            if entry.id == host.selectedEntryID, let current = host.transcript {
                var updated = current
                for name in renames { updated = updated.renamingSpeaker(name, to: newName) }
                let edit = SpeakerAssignmentEdit(assign: [newName: survivor], clear: renames)
                if updated != current {
                    host.applyTranscriptEdit(
                        updated, actionName: String(localized: "Rename Person"), textChanged: true, favorites: nil, notes: nil,
                        assignments: edit, undoable: false
                    )
                } else {
                    applySpeakerAssignmentEdit(edit)
                }
                await awaitSpeakerAssignmentWrites()
                continue
            }
            if !renames.isEmpty {
                do {
                    try await library.mutateTranscript(for: entry.id) { stored in
                        for name in renames { stored = stored.renamingSpeaker(name, to: newName) }
                    }
                } catch {
                    ParolaLog.error(.library, "person rename not written", Self.entryFields(entry.id, error))
                    continue
                }
            }
            await mutateAssignments(for: entry.id) { map in
                map = map.filter { $0.value != personID }
                map[newName] = survivor
            }
        }
    }

    // MARK: - Writing the map

    private func mutateAssignments(
        for entryID: LibraryEntry.ID,
        _ transform: @escaping @Sendable (inout [String: UUID]) -> Void
    ) async {
        scheduleAssignmentWrite(for: entryID, transform)
        await awaitSpeakerAssignmentWrites()
    }

    /// Queues one map transform behind the last, so the bundle sees them in the order they were made.
    func scheduleAssignmentWrite(
        for entryID: LibraryEntry.ID,
        _ transform: @escaping @Sendable (inout [String: UUID]) -> Void
    ) {
        guard let host else { return }
        let previous = speakerAssignmentWriteTask
        let serial = (speakerAssignmentWriteSerials[entryID] ?? 0) &+ 1
        speakerAssignmentWriteSerials[entryID] = serial
        speakerAssignmentWriteTask = Task { [library] in
            await previous?.value
            do {
                let updated = try await library.mutateSpeakerAssignments(for: entryID, transform)
                if speakerAssignmentWriteSerials[entryID] == serial {
                    host.patchLibraryEntry(id: entryID) { $0.speakerAssignments = updated }
                }
                host.voiceMapChanged(entryID)
            } catch {
                ParolaLog.error(.library, "speaker assignments not written", Self.entryFields(entryID, error))
            }
            await speakerAssignmentWriteHook?()
        }
    }

    func awaitSpeakerAssignmentWrites() async {
        await speakerAssignmentWriteTask?.value
    }

    private static func entryFields(_ entryID: LibraryEntry.ID, _ error: any Error) -> [LogField: LogValue] {
        var fields: [LogField: LogValue] = [.error: .error(error)]
        if let uuid = UUID(uuidString: entryID) { fields[.entry] = .id(uuid) }
        return fields
    }

    // MARK: - Unnamed speakers

    /// Selects the first line of the next speaker with no person and a detected label, wrapping; says so when none is left.
    func jumpToNextUnnamedSpeaker() {
        guard let host else { return }
        guard let transcript = host.transcript else { return }
        let named = Set(speakerAssignments.filter { person(id: $0.value) != nil }.keys)
        guard let line = UnnamedSpeakers.nextFirstLine(after: playback.currentSegmentID, in: transcript.segments, named: named) else {
            noteEverySpeakerNamed(host: host)
            return
        }
        playback.jump(toSeconds: line.start)
        playback.currentSegmentID = line.id
        playback.pendingRevealSegmentID = line.id
    }

    private func noteEverySpeakerNamed(host: any PeopleHost) {
        guard host.exportNotice.map({ $0.actions.isEmpty && $0.tone != .failure }) ?? true else { return }
        host.exportNotice = ExportNotice(
            message: String(localized: "Every speaker has a name."), failures: [], folder: nil, tone: .info
        )
    }
}

/// The entry and the lines a name was given for, checked again after an await so a switch or a re-run leaves it unwritten.
private struct NamingTarget: Equatable {
    let entryID: LibraryEntry.ID?
    let lines: [String]

    @MainActor
    init(_ host: any PeopleHost, _ named: (TranscriptSegment) -> Bool) {
        entryID = host.selectedEntryID
        lines = host.transcript?.segments.filter(named).map { "\($0.id)\u{1F}\($0.text)" } ?? []
    }
}

/// Where Jump to Next Unnamed Speaker lands: the next first line of a speaker with no person and a detected label.
enum UnnamedSpeakers {
    static func nextFirstLine(
        after current: TranscriptSegment.ID?,
        in segments: [TranscriptSegment],
        named: Set<String>
    ) -> TranscriptSegment? {
        var seen: Set<String> = []
        var firstLines: [(index: Int, line: TranscriptSegment)] = []
        for (index, segment) in segments.enumerated() {
            guard let speaker = segment.speaker, seen.insert(speaker).inserted,
                  !named.contains(speaker), AppModel.isDetectedSpeakerLabel(speaker) else { continue }
            firstLines.append((index, segment))
        }
        let position = current.flatMap { id in segments.firstIndex { $0.id == id } } ?? -1
        return (firstLines.first { $0.index > position } ?? firstLines.first)?.line
    }
}
