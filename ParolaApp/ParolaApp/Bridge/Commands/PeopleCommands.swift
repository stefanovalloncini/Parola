import Foundation
import ParolaCore

extension ParolaAutomationServer {
    func peopleCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "assignSpeaker",
                area: .transcript,
                summary: "Assigns a speaker label in the open transcript to a person, creating them when the name is new. Every segment carrying the label takes the person's name. Replies {speakerLabel, person, speakerAssignments}.",
                kind: .mutating,
                args: [
                    .init(name: "speakerLabel", kind: .string(), required: true, summary: "Speaker label as the segments carry it"),
                    .init(name: "personName", kind: .string(), required: true, summary: "Who that speaker is"),
                ],
                handler: { args, ctx in
                    let label = try args.string("speakerLabel").trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = try args.string("personName").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !label.isEmpty else {
                        throw AutomationError.invalidArgs(field: "speakerLabel", reason: "must not be blank")
                    }
                    guard !name.isEmpty else {
                        throw AutomationError.invalidArgs(field: "personName", reason: "must not be blank")
                    }
                    guard let transcript = ctx.model.transcript else {
                        throw AutomationError.precondition("no transcript is open")
                    }
                    guard transcript.uniqueSpeakers.contains(label) else {
                        throw AutomationError.notFound(kind: "speaker", id: label)
                    }
                    await ctx.model.peopleController.assignSpeaker(label: label, toNewPersonNamed: name)
                    guard let person = await ctx.model.peopleController.peopleStore.person(named: name) else {
                        throw AutomationError.internal("the person was not recorded")
                    }
                    return .object([
                        "speakerLabel": .string(person.name),
                        "person": Self.personState(person, usageCount: ctx.model.peopleController.usageCount(of: person)),
                        "speakerAssignments": Self.speakerAssignmentsState(ctx.model),
                    ])
                }
            ),

            AutomationCommand(
                name: "suggestSpeakerNames",
                area: .transcript,
                summary: "Reads an entry for the names its unnamed speakers give away, on the Summary model while it stays on this Mac, and waits for it. The names stay in the app until someone presses Use; the reply says which speakers got a suggestion. Replies {entryID, suggestedFor}.",
                kind: .async,
                args: [
                    .init(name: "entryID", kind: .string(), required: false, summary: "The entry's id, from listEntries; the open entry when left out"),
                ],
                handler: { args, ctx in
                    try ctx.require(.ai)
                    let suggester = ctx.model.peopleController.nameSuggester
                    let offThisMac = AutomationError.precondition("the Summary model sends text off this Mac; only Suggest Names in the app reads with it")
                    guard suggester.summaryModelStaysOnThisMac() else { throw offThisMac }
                    let entryID: LibraryEntry.ID? = args.contains("entryID") ? try args.string("entryID") : ctx.model.selectedEntryID
                    guard let entryID else { throw AutomationError.precondition("no entry is open") }
                    guard ctx.model.libraryEntry(id: entryID) != nil else {
                        throw AutomationError.notFound(kind: "entry", id: entryID)
                    }
                    guard let run = suggester.suggestNames(in: entryID, localOnly: true) else {
                        throw AutomationError.precondition("names are already being suggested for this entry")
                    }
                    await run.value
                    guard !suggester.stoppedOffThisMac.contains(entryID) else { throw offThisMac }
                    return .object([
                        "entryID": .string(entryID),
                        "suggestedFor": Self.suggestedForState(ctx.model.libraryEntry(id: entryID)),
                    ])
                }
            ),

            AutomationCommand(
                name: "listPeople",
                area: .library,
                summary: "The people directory: id, name, usageCount and colorIndex, most used first.",
                kind: .sync,
                handler: { _, ctx in
                    .object(["people": Self.peopleState(ctx.model)])
                }
            ),

            AutomationCommand(
                name: "setPersonFilter",
                area: .library,
                summary: "Filters the library list to one person, the way a PEOPLE sidebar row does. Pass no id, or null, to clear it.",
                kind: .mutating,
                args: [
                    .init(name: "personID", kind: .string(), required: false, summary: "Person id from listPeople; null clears the filter"),
                ],
                handler: { args, ctx in
                    guard let raw = args.rawValue("personID"), raw != .null else {
                        ctx.model.browsePerson(nil)
                        return .object(["personFilter": .null, "entryCount": .int(ctx.model.libraryEntries.count)])
                    }
                    guard case .string(let text) = raw, let id = UUID(uuidString: text) else {
                        throw AutomationError.invalidArgs(field: "personID", reason: "must be a UUID or null")
                    }
                    guard ctx.model.peopleController.person(id: id) != nil else {
                        throw AutomationError.notFound(kind: "person", id: text)
                    }
                    ctx.model.browsePerson(id)
                    return .object([
                        "personFilter": .string(id.uuidString),
                        "entryCount": .int(ctx.model.peopleController.entries(withPerson: id).count),
                    ])
                }
            ),
        ]
    }

    static func personState(_ person: Person, usageCount: Int) -> AutomationValue {
        .object([
            "id": .string(person.id.uuidString),
            "name": .string(person.name),
            "usageCount": .int(usageCount),
            "colorIndex": .int(person.colorIndex),
        ])
    }

    static func peopleState(_ model: AppModel) -> AutomationValue {
        .array(model.peopleController.peopleByUse.map { personState($0, usageCount: model.peopleController.usageCount(of: $0)) })
    }

    /// The labels an entry holds a name suggestion for. The names stay out: a guess is not for other tools to read as fact.
    static func suggestedForState(_ entry: LibraryEntry?) -> AutomationValue {
        .array((entry?.manifest.speakerNameSuggestions?.offered ?? []).map { .string($0.label) })
    }

    /// The open entry's speakers with a name suggestion showing, and whether a run is reading it.
    static func nameSuggestionsState(_ model: AppModel) -> AutomationValue {
        let suggester = model.peopleController.nameSuggester
        let showing = model.peopleController.transcriptSpeakers.filter { suggester.suggestion(for: $0) != nil }
        return .object(["suggestedFor": .array(showing.map { .string($0) }), "reading": .bool(suggester.isReadingOpenEntry)])
    }

    /// The open entry's map, as label → person id.
    static func speakerAssignmentsState(_ model: AppModel) -> AutomationValue {
        .object(model.peopleController.speakerAssignments.mapValues { .string($0.uuidString) })
    }
}
