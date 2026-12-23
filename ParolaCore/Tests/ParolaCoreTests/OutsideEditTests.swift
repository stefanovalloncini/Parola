import Foundation
import Testing
import ParolaCore

@Suite("Changes another program makes")
struct OutsideEditTests {
    @Test("saving a list of notes keeps a stored line the list has never had, and drops one it let go of")
    func savedNotesKeepUnseenLines() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-outside-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = LibraryStore(libraryURL: url, extraIndexer: nil)
        let transcript = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 60, text: "Hello.")], language: "en", modelName: "m")
        let entry = try await store.add(transcript: transcript, audioSource: nil)
        let typed = TakeNote(time: 1, text: "typed"), dropped = TakeNote(time: 2, text: "dropped"), sent = TakeNote(time: 3, text: "sent")
        try await store.setTakeNotes([typed, dropped, sent], for: entry.id)

        let saved = try await store.setTakeNotes([typed], for: entry.id, seen: [typed.id, dropped.id])
        #expect(saved.takeNotes == [typed, sent])
    }

    @Test("a pair counts as there only when its entry is on and runs everywhere asked")
    func pairsAlreadyThere() {
        let dictation = FindReplaceRule(find: "Post Gress", replace: "Postgres", appliesTo: .dictation)
        let off = FindReplaceRule(find: "teh", replace: "the", enabled: false)
        let words = [dictation, off]
        #expect(words.addition(heard: "post gress ", written: "Postgres", appliesTo: .dictation) == .there(dictation))
        #expect(words.addition(heard: "post gress", written: "Postgres", appliesTo: .both) == .refused(dictation))
        #expect(words.addition(heard: "post gress", written: "PostgreSQL", appliesTo: .dictation) == .refused(dictation))
        #expect(words.addition(heard: "teh", written: "the", appliesTo: .both) == .refused(off))
        #expect(words.addition(heard: "kubectl", written: "kubectl", appliesTo: .both) == .new)
        #expect(WordRow(off).refusal.contains(off.id.uuidString))
    }
}
