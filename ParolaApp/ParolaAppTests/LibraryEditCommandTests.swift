import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("Bridge commands that change words and entries", .timeLimit(.minutes(1)))
struct LibraryEditCommandTests {
    let undo = UndoManager()
    let defaults = temporaryDefaults()

    private func makeModel(_ label: String) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL(label))
        undo.groupsByEvent = false
        model.undoManager = undo
        return model
    }

    private func add(_ text: String, to model: AppModel) async throws -> LibraryEntry {
        try await model.library.add(
            transcript: Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 60, text: text)], language: "en", modelName: "stub", durationSeconds: 60
            ),
            audioSource: nil
        )
    }

    private func send(
        _ server: ParolaAutomationServer, _ command: String, _ args: [String: AutomationValue]
    ) async -> AutomationResponse {
        await server.dispatch(id: "1", cmd: command, args: AutomationArgs(args))
    }

    @Test("a word sent over the bridge and a word added in the app both stay, in the list and in the settings")
    func wordsFromBothSidesStay() async throws {
        let model = makeModel("bridge-words")
        let server = try ParolaAutomationServer(model: model)
        model.ruleLists.wordRules = [FindReplaceRule(find: "post gress", replace: "Postgres")]

        let sent = await send(server, "addWord", ["heard": .string("cube cuttle"), "written": .string("kubectl")])
        #expect(sent.error == nil)
        model.ruleLists.wordRules.append(FindReplaceRule(find: "teh", replace: "the"))

        let heard = ["post gress", "cube cuttle", "teh"]
        #expect(model.ruleLists.wordRules.map(\.find) == heard)
        #expect(TranscriptRules.wordList(from: defaults).map(\.find) == heard)
    }

    @Test("a heard text that is there with another written form, and an unknown id, change nothing in Words or Snippets")
    func refusedWordsChangeNothing() async throws {
        let model = makeModel("bridge-words-refused")
        let server = try ParolaAutomationServer(model: model)
        model.ruleLists.wordRules = [FindReplaceRule(find: "post gress", replace: "Postgres")]
        model.ruleLists.snippets = [Snippet(trigger: "my address", replacement: "12 Main Street")]
        let words = model.ruleLists.wordRules
        let snippets = model.ruleLists.snippets

        let other = await send(server, "addWord", ["heard": .string(" Post Gress "), "written": .string("Postgrex")])
        #expect(other.error?.code == "PRECONDITION")
        let longer = await send(server, "addWord", ["heard": .string("x"), "written": .string(String(repeating: "x", count: 201))])
        let hidden = await send(server, "addWord", ["heard": .string("x"), "written": .string("a\u{1B}[2J")])
        #expect([longer, hidden].map(\.error?.code) == ["INVALID_ARGS", "INVALID_ARGS"])
        let snippet = await send(server, "addSnippet", ["trigger": .string("My address"), "replacement": .string("elsewhere")])
        #expect(snippet.error?.code == "PRECONDITION")
        for command in ["removeWord", "removeSnippet"] {
            let unknown = await send(server, command, ["id": .string(UUID().uuidString)])
            #expect(unknown.error?.code == "NOT_FOUND")
        }

        #expect(model.ruleLists.wordRules == words)
        #expect(model.ruleLists.snippets == snippets)
    }

    @Test("an unknown id and an entry in Recently Deleted are refused, and nothing on disk changes")
    func entriesOutOfReachAreRefused() async throws {
        let model = makeModel("bridge-entries-refused")
        let server = try ParolaAutomationServer(model: model)
        let kept = try await add("kept", to: model)
        let deleted = try await add("deleted", to: model)
        try await model.library.delete(deleted.id)
        await model.refreshLibraryAndWait()
        let before = try await [model.library.load(kept.id), model.library.load(deleted.id)].map(\.document.manifest)

        let edits: [(String, [String: AutomationValue])] = [
            ("renameEntry", ["title": .string("New")]),
            ("setEntryLabels", ["labels": .array([.string("Work")])]),
            ("moveEntryToFolder", ["folder": .string("")]),
            ("addEntryNote", ["text": .string("A note")]),
        ]
        for (command, args) in edits {
            for (id, code) in [("nope", "NOT_FOUND"), ("../\(kept.id)", "NOT_FOUND"), (deleted.id, "PRECONDITION")] {
                let reply = await send(server, command, args.merging(["id": .string(id)]) { _, id in id })
                #expect(reply.error?.code == code, "\(command) \(id)")
            }
        }

        let after = try await [model.library.load(kept.id), model.library.load(deleted.id)].map(\.document.manifest)
        #expect(after == before)
        #expect(!undo.canUndo)
    }

    @Test("a note sent while a line is being written, and never shown in the open list, stays, and undoing the written line leaves the sent one")
    func sentNoteJoinsTheLineBeingWritten() async throws {
        let model = makeModel("bridge-note")
        let server = try ParolaAutomationServer(model: model)
        let entry = try await add("budget", to: model)
        await model.refreshLibraryAndWait()
        try await model.openEntry(entry.id)
        let notes = EntryNotes(entryID: entry.id, model: model)
        let typed = UUID()
        notes.write(typed, text: "Ask Anna", isNew: true)

        let sent = await send(server, "addEntryNote", ["id": .string(entry.id), "text": .string("Budget is final"), "time": .int(30)])
        #expect(sent.error == nil)
        notes.write(typed, text: "Ask Anna about it", isNew: false)
        notes.settle()
        await waitUntil { !model.hasTranscriptWriteOutstanding }
        let both = try await model.library.load(entry.id).entry.takeNotes
        #expect(both.map(\.text) == ["Ask Anna about it", "Budget is final"])

        undo.undo()
        await waitUntil { !model.hasTranscriptWriteOutstanding }
        let left = try await model.library.load(entry.id).entry.takeNotes
        #expect(left.map(\.text) == ["Budget is final"])
    }

    @Test("labels are replaced, added to and cleared on the one entry named")
    func labelsOnOneEntry() async throws {
        let model = makeModel("bridge-labels")
        let server = try ParolaAutomationServer(model: model)
        let entry = try await add("one", to: model)
        let other = try await add("two", to: model)
        try await model.library.setLabels([entry.id: ["Old"], other.id: ["Old"]])
        await model.refreshLibraryAndWait()

        func labels(_ names: [String], keep: Bool) async throws -> [String] {
            let reply = await send(server, "setEntryLabels", [
                "id": .string(entry.id), "labels": .array(names.map { .string($0) }), "keepExisting": .bool(keep),
            ])
            #expect(reply.error == nil)
            return try await model.library.load(entry.id).entry.labels
        }
        let added = try await labels(["Work"], keep: true)
        #expect(added == ["Old", "Work"])
        let replaced = try await labels(["Interview"], keep: false)
        #expect(replaced == ["Interview"])
        let blank = await send(server, "setEntryLabels", ["id": .string(entry.id), "labels": .array([.string("")])])
        #expect(blank.error?.code == "INVALID_ARGS")
        let kept = try await model.library.load(entry.id).entry.labels
        #expect(kept == ["Interview"])
        let cleared = try await labels([], keep: false)
        #expect(cleared.isEmpty)
        let untouched = try await model.library.load(other.id).entry.labels
        #expect(untouched == ["Old"])
    }
}
