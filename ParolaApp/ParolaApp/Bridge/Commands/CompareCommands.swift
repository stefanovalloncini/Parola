import Foundation
import ParolaCore

extension ParolaAutomationServer {
    func compareCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "compareWithPrevious",
                area: .library,
                summary: "Compares a library entry's transcript with the one its last Transcribe Again replaced, as Transcript ▸ Compare with Previous does, opening the entry first if it isn't the one showing. Replies {entryID, changes, previous, current, items}: each side's model, language and transcribedAt (seconds since 1970), and up to `limit` changes in order, each with kind (added, removed or replaced), start and end in seconds, and the words removed and added. PRECONDITION when the entry keeps no previous transcript.",
                kind: .mutating,
                args: [
                    .init(name: "entryID", kind: .string(), required: true, summary: "Library entry ID"),
                    .init(name: "ignoresPunctuationAndCase", kind: .boolean, required: false, summary: "Count only word changes, as the comparison does by default", defaultValue: .bool(true)),
                    .init(name: "limit", kind: .integer, required: false, summary: "Most changes listed in items", defaultValue: .int(200)),
                ],
                handler: { args, ctx in
                    let id = try args.string("entryID")
                    try await Self.openToCompare(id, model: ctx.model)
                    guard let pair = await ctx.model.transcriptPair() else {
                        throw AutomationError.precondition("entry \(id) keeps no previous transcript")
                    }
                    let tolerant = try args.optionalBool("ignoresPunctuationAndCase") ?? true
                    let limit = max(0, try args.optionalInt("limit") ?? 200)
                    let diff = TranscriptDiff(
                        previous: pair.previous.transcript, current: pair.current.transcript, options: tolerant ? .tolerant : .exact
                    )
                    return .object([
                        "entryID": .string(id),
                        "changes": .int(diff.changes.count),
                        "previous": Self.versionValue(pair.previous),
                        "current": Self.versionValue(pair.current),
                        "items": .array(diff.changes.prefix(limit).map { Self.changeValue($0, in: diff) }),
                    ])
                }
            ),

            AutomationCommand(
                name: "openComparison",
                area: .test,
                summary: "Test mode: opens Compare with Previous in the main window on an entry, as Transcript ▸ Compare with Previous does, opening the entry first if it isn't the one showing. Replies {entryID, opened}; PRECONDITION when the entry keeps no previous transcript.",
                kind: .mutating,
                args: [
                    .init(name: "entryID", kind: .string(), required: true, summary: "Library entry ID"),
                ],
                handler: { args, ctx in
                    let id = try args.string("entryID")
                    try await Self.openToCompare(id, model: ctx.model)
                    guard ctx.model.openEntryPreviousTranscript != nil else {
                        throw AutomationError.precondition("entry \(id) keeps no previous transcript")
                    }
                    NotificationCenter.default.post(name: .parolaOpenComparison, object: nil)
                    return .object(["entryID": .string(id), "opened": .bool(true)])
                }
            ),

            AutomationCommand(
                name: "keepTranscript",
                area: .library,
                summary: "Presses Keep This One in Compare with Previous, opening the entry first if it isn't the one showing. `previous` puts back the transcript the last Transcribe Again replaced, landing as a Transcribe Again does (favorites go back to the take's markers, notes and the speaker map are cleared, flags stay); `current` keeps the transcript the entry shows and stops keeping the other. Edit ▸ Undo takes either back. Replies {entryID, kept}; PRECONDITION when the entry keeps no previous transcript.",
                kind: .mutating,
                args: [
                    .init(name: "entryID", kind: .string(), required: true, summary: "Library entry ID"),
                    .init(name: "side", kind: .string(enum: ["previous", "current"]), required: true, summary: "Which transcript to keep"),
                ],
                handler: { args, ctx in
                    let id = try args.string("entryID")
                    let side = try args.string("side")
                    try await Self.openToCompare(id, model: ctx.model)
                    guard ctx.model.openEntryPreviousTranscript != nil else {
                        throw AutomationError.precondition("entry \(id) keeps no previous transcript")
                    }
                    let kept = await (side == "previous" ? ctx.model.keepPreviousTranscript() : ctx.model.keepCurrentTranscript())
                    guard kept else { throw AutomationError.precondition("the transcript could not be kept") }
                    return .object(["entryID": .string(id), "kept": .string(side)])
                }
            ),
        ]
    }

    @MainActor
    private static func openToCompare(_ id: LibraryEntry.ID, model: AppModel) async throws {
        guard model.libraryEntry(id: id) != nil else {
            throw AutomationError.invalidArgs(field: "entryID", reason: "no library entry with id \(id)")
        }
        if model.selectedEntryID != id {
            model.loadEntry(id)
            _ = await pollUntilHolds(on: model.clock, timeoutMs: 4_000, everyMs: 25) {
                model.selectedEntryID == id && model.transcript != nil
            }
        }
        guard model.selectedEntryID == id else { throw AutomationError.precondition("entry \(id) could not be opened") }
    }

    private static func versionValue(_ version: TranscriptVersion) -> AutomationValue {
        .object([
            "model": .string(version.modelName),
            "language": .string(version.language),
            "transcribedAt": .double(version.transcribedAt.timeIntervalSince1970),
        ])
    }

    private static func changeValue(_ change: TranscriptDiff.Change, in diff: TranscriptDiff) -> AutomationValue {
        let kind = switch change.kind {
        case .added: "added"
        case .removed: "removed"
        case .replaced: "replaced"
        }
        return .object([
            "kind": .string(kind),
            "start": .double(change.start),
            "end": .double(change.end),
            "removed": .string(CompareText.text(diff.previous, change.previous)),
            "added": .string(CompareText.text(diff.current, change.current)),
        ])
    }
}
