import Foundation
import ParolaCore

/// The names a take's speakers were given while it recorded, settled to people when it lands.
struct LiveSpeakerNaming: Equatable, Sendable {
    /// Each label the take gave → the person's name it lands under.
    var renames: [String: String] = [:]
    var people: [String: UUID] = [:]
    /// The name your own side was given, which the full pass finds by channel rather than by time.
    var me: String?

    var assignment: SpeakerAssignmentEdit { SpeakerAssignmentEdit(assign: people) }
}

extension AppModel {

    /// The labels the live take shows under `shown`: one, or several the user gave the same name.
    func liveSpeakerLabels(showing shown: String) -> [String] {
        guard let live = liveMeeting else { return [] }
        let labels = Set(live.segments.compactMap(\.speaker))
        return labels.filter { (live.names[$0]?.name ?? $0) == shown }.sorted()
    }

    func livePerson(showing shown: String) -> Person? {
        guard let live = liveMeeting else { return nil }
        return liveSpeakerLabels(showing: shown).lazy.compactMap { live.names[$0]?.personID }.first.flatMap(person(id:))
    }

    /// A typed name that someone in the directory already has stands for them.
    func nameLiveSpeaker(_ shown: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let known = person(named: trimmed) {
            nameLiveSpeaker(shown, to: known)
        } else {
            setLiveName(LiveSpeakerName(name: trimmed), for: shown)
        }
    }

    func nameLiveSpeaker(_ shown: String, to person: Person) {
        setLiveName(LiveSpeakerName(name: person.name, personID: person.id), for: shown)
    }

    private func setLiveName(_ given: LiveSpeakerName, for shown: String) {
        guard let live = liveMeeting else { return }
        for label in liveSpeakerLabels(showing: shown) {
            live.names[label] = given.name == label && given.personID == nil ? nil : given
        }
        mirrorLiveMeeting(live)
    }

    /// At landing: every name becomes a person, made when the directory has nobody by that name.
    func settleLiveSpeakerNames(of live: LiveMeetingTake) async -> LiveSpeakerNaming {
        var naming = LiveSpeakerNaming()
        guard !live.names.isEmpty else { return naming }
        for (label, given) in live.names.sorted(by: { $0.key < $1.key }) {
            let stored = given.personID.flatMap(person(id:))?.name ?? given.name
            let person = await peopleStore.recordUsage(name: stored)
            naming.renames[label] = person.name
            naming.people[person.name] = person.id
            if label == live.meLabel { naming.me = person.name }
        }
        await refreshPeople()
        return naming
    }

    /// The full pass's labels that take the names given during the take, and the people they then stand for.
    func carryLiveSpeakerNames(onto result: Transcript, from pass: LivePass) -> (transcript: Transcript, assignment: SpeakerAssignmentEdit?) {
        let naming = pass.naming
        guard !naming.people.isEmpty else { return (result, nil) }
        let meLabel = meetingMeLabel
        var others = Set(naming.people.keys)
        if let me = naming.me { others.remove(me) }
        var moves = LiveSpeakerNameCarry.carry(others, from: pass.live.segments, to: result.segments, leaving: [meLabel])
        if let me = naming.me, result.segments.contains(where: { $0.speaker == meLabel }) { moves[meLabel] = me }
        guard !moves.isEmpty else { return (result, nil) }
        let assign = Dictionary(moves.values.compactMap { name in naming.people[name].map { (name, $0) } }) { first, _ in first }
        return (result.renamingSpeakers(moves), SpeakerAssignmentEdit(assign: assign))
    }
}
