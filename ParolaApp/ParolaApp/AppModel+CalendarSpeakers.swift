import Foundation
import ParolaCore

/// One name a speaker picker offers: someone in the directory, a calendar guest who isn't yet, or both at once.
struct SpeakerChoice: Identifiable, Equatable {
    var person: Person?
    var guest: SpeakerCandidate?

    var name: String { person?.name ?? guest?.name ?? "" }
    var fromCalendar: Bool { guest != nil }

    var id: String {
        if let person { return person.id.uuidString }
        return "guest:" + (guest?.email ?? Person.normalizedName(name))
    }
}

extension AppModel {

    /// The directory's person for a guest: the one given that email first, then the one with exactly that name.
    nonisolated static func person(for guest: SpeakerCandidate, in people: [Person]) -> Person? {
        if let email = guest.email, let known = people.first(where: { $0.has(email: email) }) { return known }
        let key = Person.normalizedName(guest.name)
        return people.first { Person.normalizedName($0.name) == key }
    }

    /// The calendar's guests first, in the event's order and as themselves when the directory knows them, then everyone else as
    /// `people` orders them; narrowed to the names that hold `typed`.
    nonisolated static func speakerChoices(guests: [SpeakerCandidate], people: [Person], typed: String = "") -> [SpeakerChoice] {
        var choices: [SpeakerChoice] = []
        var offered = Set<UUID>()
        for guest in guests {
            let known = person(for: guest, in: people)
            if let known {
                guard offered.insert(known.id).inserted else { continue }
            }
            choices.append(SpeakerChoice(person: known, guest: guest))
        }
        choices += people.filter { !offered.contains($0.id) }.map { SpeakerChoice(person: $0) }
        let query = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return choices }
        return choices.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    /// The guests of the open entry's calendar event.
    var selectedEntrySpeakerCandidates: [SpeakerCandidate] {
        selectedEntryID.flatMap { libraryEntry(id: $0) }?.speakerCandidates ?? []
    }

    /// The guests of the event the take recording now started during.
    func liveSpeakerCandidates(inTake takeID: Int?) -> [SpeakerCandidate] {
        guard let session = recording, takeID.map({ $0 == session.takeID }) ?? true else { return [] }
        return session.speakerCandidates
    }

    /// The email of the guest a name was picked from, so the person made for it can be known again by it.
    nonisolated static func guestEmail(for name: String, in guests: [SpeakerCandidate]) -> String? {
        let key = Person.normalizedName(name)
        return guests.first { Person.normalizedName($0.name) == key && $0.email != nil }?.email
    }
}
