import Foundation
import ParolaCore

/// The names a take's speakers were given while it recorded, settled to people when it lands.
struct LiveSpeakerNaming: Codable, Equatable, Sendable {
    /// Each label the take gave → the person's name it lands under.
    var renames: [String: String] = [:]
    var people: [String: UUID] = [:]
    /// The name your own side was given, which the full pass finds by channel rather than by time.
    var me: String?

    var assignment: SpeakerAssignmentEdit { SpeakerAssignmentEdit(assign: people) }
}

/// A name being typed in the floating panel for one live speaker, and the person the arrow keys reached.
struct LiveNamingEdit: Equatable {
    let takeID: Int
    let speaker: String
    let rowID: Int
    var text = ""
    var highlighted: Int?
}

/// A take's names when its transcript comes from the old run instead of its live text: placed by time, if the time base held.
struct LiveTakeNames: Sendable {
    var segments: [TranscriptSegment]
    var given: [String: UUID?]
    var me: String?
    var placeable: Bool
    var guests: [SpeakerCandidate] = []

    var isEmpty: Bool { given.isEmpty }
}

extension AppModel {
    static let liveNamingMatchLimit = 5

    /// A speaker the detector couldn't tell apart stands for several voices, so it is never named.
    nonisolated static func canNameLiveSpeaker(_ speaker: String) -> Bool {
        speaker != VoiceMatcher.unknownSpeaker
    }

    /// The labels the live take shows under `shown`: one, or several the user gave the same name.
    func liveSpeakerLabels(showing shown: String) -> [String] {
        guard let live = liveMeeting else { return [] }
        let labels = Set(live.segments.compactMap(\.speaker))
        return labels.filter { (live.names[$0]?.name ?? $0) == shown }.sorted()
    }

    func livePerson(showing shown: String) -> Person? {
        guard let live = liveMeeting else { return nil }
        return liveSpeakerLabels(showing: shown).lazy.compactMap { live.names[$0]?.personID }.first.flatMap(peopleController.person(id:))
    }

    /// A typed name that someone in the directory already has stands for them. A take other than `takeID` is left alone.
    func nameLiveSpeaker(_ shown: String, to name: String, inTake takeID: Int? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let known = peopleController.person(named: trimmed) {
            nameLiveSpeaker(shown, to: known, inTake: takeID)
        } else {
            setLiveName(LiveSpeakerName(name: trimmed), for: shown, inTake: takeID)
        }
    }

    func nameLiveSpeaker(_ shown: String, to person: Person, inTake takeID: Int? = nil) {
        setLiveName(LiveSpeakerName(name: person.name, personID: person.id), for: shown, inTake: takeID)
    }

    /// A guest nobody in the directory matches goes by their name; the person is made, with their email, when the take lands.
    func nameLiveSpeaker(_ shown: String, to choice: SpeakerChoice, inTake takeID: Int? = nil) {
        if let person = choice.person {
            nameLiveSpeaker(shown, to: person, inTake: takeID)
        } else {
            setLiveName(LiveSpeakerName(name: choice.name), for: shown, inTake: takeID)
        }
    }

    private func setLiveName(_ given: LiveSpeakerName, for shown: String, inTake takeID: Int?) {
        guard let live = liveMeeting, takeID.map({ $0 == live.takeID }) ?? true, Self.canNameLiveSpeaker(shown) else { return }
        live.rename(liveSpeakerLabels(showing: shown), to: given)
        mirrorLiveMeeting(live)
    }

    // MARK: - Typing a name in the panel

    func beginLiveNaming(_ speaker: String, row: Int) {
        guard let live = liveMeeting, Self.canNameLiveSpeaker(speaker), !liveSpeakerLabels(showing: speaker).isEmpty else { return }
        liveNaming = LiveNamingEdit(takeID: live.takeID, speaker: speaker, rowID: row)
        liveNamingKeyHandler?(true)
    }

    /// The names offered under the field: the calendar's guests, then the most used people, narrowed to those that hold what is typed.
    var liveNamingMatches: [SpeakerChoice] {
        guard let edit = liveNaming else { return [] }
        let choices = Self.speakerChoices(guests: liveSpeakerCandidates(inTake: edit.takeID), people: peopleController.peopleByUse, typed: edit.text)
        return Array(choices.prefix(Self.liveNamingMatchLimit))
    }

    func setLiveNamingText(_ text: String) {
        guard liveNaming != nil, liveNaming?.text != text else { return }
        liveNaming?.text = text
        liveNaming?.highlighted = nil
    }

    /// The arrow keys walk the people offered; past the first, up goes back to the typed name.
    func moveLiveNamingHighlight(by step: Int) {
        guard let edit = liveNaming else { return }
        let count = liveNamingMatches.count
        guard count > 0 else { return }
        let next = (edit.highlighted ?? -1) + step
        liveNaming?.highlighted = next < 0 ? nil : min(next, count - 1)
    }

    /// Return: the person the arrows reached, or the typed name.
    func commitLiveNaming() {
        guard let edit = liveNaming else { return }
        let matches = liveNamingMatches
        if let index = edit.highlighted, matches.indices.contains(index) {
            nameLiveSpeaker(edit.speaker, to: matches[index], inTake: edit.takeID)
        } else {
            nameLiveSpeaker(edit.speaker, to: edit.text, inTake: edit.takeID)
        }
        endLiveNaming()
    }

    func pickLiveNaming(_ choice: SpeakerChoice) {
        guard let edit = liveNaming else { return }
        nameLiveSpeaker(edit.speaker, to: choice, inTake: edit.takeID)
        endLiveNaming()
    }

    /// Esc, a click elsewhere, or the take ending: the edit goes and the panel gives the keyboard back.
    func endLiveNaming() {
        guard liveNaming != nil else { return }
        liveNaming = nil
        liveNamingKeyHandler?(false)
    }

    // MARK: - Landing

    /// Every name becomes a person, made when the directory has nobody by it; one use each, however many labels share it.
    /// A name picked from the calendar's guests brings the guest's email along.
    private func settlePeople(_ given: [String: UUID?], guests: [SpeakerCandidate] = []) async -> [String: Person] {
        var settled: [String: Person] = [:]
        var counted: [String: Person] = [:]
        for (name, personID) in given.sorted(by: { $0.key < $1.key }) {
            let stored = personID.flatMap(peopleController.person(id:))?.name ?? name
            let key = Person.normalizedName(stored)
            if let person = counted[key] {
                settled[name] = person
                continue
            }
            let person = await peopleController.peopleStore.recordUsage(name: stored, email: Self.guestEmail(for: stored, in: guests))
            counted[key] = person
            settled[name] = person
        }
        if !given.isEmpty { await peopleController.refreshPeople() }
        return settled
    }

    /// At a live landing: every name the take shows lands, linked to its person.
    func settleLiveSpeakerNames(of live: LiveMeetingTake, guests: [SpeakerCandidate] = []) async -> LiveSpeakerNaming {
        var naming = LiveSpeakerNaming()
        guard !live.names.isEmpty else { return naming }
        var given: [String: UUID?] = [:]
        for name in live.names.values { given[name.name] = given[name.name] ?? name.personID }
        let settled = await settlePeople(given, guests: guests)
        for (label, name) in live.names {
            guard let person = settled[name.name] else { continue }
            naming.renames[label] = person.name
            naming.people[person.name] = person.id
            if label == live.meLabel { naming.me = person.name }
        }
        return naming
    }

    /// What a take whose live text won't land still has to place: its named lines, and whether their times match its audio.
    func keptLiveNames(of live: LiveMeetingTake) -> LiveTakeNames? {
        guard !live.names.isEmpty else { return nil }
        var given: [String: UUID?] = [:]
        for name in live.names.values { given[name.name] = given[name.name] ?? name.personID }
        return LiveTakeNames(
            segments: live.shownSegments, given: given, me: live.names[live.meLabel]?.name, placeable: !live.droppedAudio,
            guests: liveSpeakerCandidates(inTake: live.takeID)
        )
    }

    /// Each full-pass label that takes a live name: your side by channel when the pass has one, the rest by time.
    func liveNameMoves(_ names: Set<String>, me: String?, from live: [TranscriptSegment], onto result: Transcript) -> [String: String] {
        let meLabel = meetingMeLabel
        let hasMe = result.segments.contains { $0.speaker == meLabel }
        var others = names
        if let me, hasMe { others.remove(me) }
        var moves = LiveSpeakerNameCarry.carry(
            others, from: live, to: result.segments, leaving: [meLabel, VoiceMatcher.unknownSpeaker]
        )
        if let me, hasMe, !moves.values.contains(me) { moves[meLabel] = me }
        return moves
    }

    /// The full pass's labels that take the names given during the take, the people they then stand for, and the names left out.
    func carryLiveSpeakerNames(
        onto result: Transcript, from pass: LivePass
    ) -> (transcript: Transcript, assignment: SpeakerAssignmentEdit?, unplaced: [String]) {
        let naming = pass.naming
        guard !naming.people.isEmpty else { return (result, nil, []) }
        let moves = liveNameMoves(Set(naming.people.keys), me: naming.me, from: pass.live.segments, onto: result)
        let placed = Set(moves.values)
        let unplaced = naming.people.keys.filter { !placed.contains($0) }.sorted()
        guard !moves.isEmpty else { return (result, nil, unplaced) }
        let assign = naming.people.filter { placed.contains($0.key) }
        return (result.renamingSpeakers(moves), SpeakerAssignmentEdit(assign: assign), unplaced)
    }

    /// A take transcribed the old way gets the names the live text showed, placed by time; people are made only for the names placed.
    func placeKeptLiveNames(
        _ kept: LiveTakeNames?, onto result: Transcript
    ) async -> (transcript: Transcript, assignment: SpeakerAssignmentEdit, unplaced: [String]) {
        guard let kept, !kept.isEmpty else { return (result, SpeakerAssignmentEdit(), []) }
        let names = Set(kept.given.keys)
        guard kept.placeable else { return (result, SpeakerAssignmentEdit(), names.sorted()) }
        let moves = liveNameMoves(names, me: kept.me, from: kept.segments, onto: result)
        let settled = await settlePeople(kept.given.filter { Set(moves.values).contains($0.key) }, guests: kept.guests)
        var renames: [String: String] = [:]
        var assign: [String: UUID] = [:]
        for (label, name) in moves {
            guard let person = settled[name] else { continue }
            renames[label] = person.name
            assign[person.name] = person.id
        }
        let unplaced = names.subtracting(moves.values).sorted()
        return (result.renamingSpeakers(renames), SpeakerAssignmentEdit(assign: assign), unplaced)
    }

    /// Names given during the take that its transcript holds nowhere: said once, in the landing's own notice.
    func noteUnplacedLiveNames(_ names: [String]) {
        guard !names.isEmpty else { return }
        exportNotice = ExportNotice(
            message: Self.unplacedLiveNamesMessage(names), failures: [], folder: nil, tone: .info
        )
    }

    nonisolated static func unplacedLiveNamesMessage(_ names: [String], bundle: Bundle = .main) -> String {
        let list = ListFormatter.localizedString(byJoining: names)
        return String(localized: "Couldn't match these names to a speaker: \(list)", bundle: bundle)
    }
}
