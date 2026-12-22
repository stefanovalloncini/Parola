import Foundation
import Testing
@testable import ParolaCore

@Suite("Bear and Apple Notes destinations")
struct LocalAppDestinationTests {

    private func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    @Test("Bear gets the title and the note text, and leaves the transcript out when the URL would be too long")
    func bearURL() {
        let payload = ObsidianNoteRendererTests.payload()
        let url = BearDestination(name: "Bear").createURL(for: payload)
        #expect(url.scheme == "bear" && url.host == "x-callback-url" && url.path == "/create")
        let fields = query(url)
        #expect(fields["title"] == "Interview")
        #expect(fields["tags"] == "work,product notes")
        let text = fields["text"] ?? ""
        #expect(text.contains("Ada and Grace go over the export rewrite"))
        #expect(text.contains("- [ ] Write the release note"))
        #expect(text.contains("**Grace:** Glad to be here"))
        #expect(!text.hasPrefix("# "))

        var long = payload
        long.favorites = []
        long.transcript.segments = (0..<2_000).map {
            TranscriptSegment(id: $0, start: Double($0), end: Double($0) + 1, text: String(repeating: "word ", count: 30), speaker: "Ada")
        }
        let shortened = query(BearDestination(name: "Bear").createURL(for: long))["text"] ?? ""
        #expect(!shortened.contains("word word"))
        #expect(shortened.contains("The transcript was left out"))
        #expect(shortened.contains("Write the release note"))
    }

    @Test("Apple Notes gets the folder, the note as HTML, and a script that quotes and markup cannot break out of")
    func notesScript() {
        var payload = ObsidianNoteRendererTests.payload()
        payload.transcript.segments[1].text = #"He said "stop" \ then <b>left</b> & went"#
        let destination = AppleNotesDestination(name: "Notes", folder: #"Talks "2026""#)
        let note = destination.note(for: payload)
        #expect(note.folder == #"Talks "2026""#)
        #expect(note.html.hasPrefix("<h1>Interview</h1>"))
        #expect(note.html.contains("<li>Write the release note</li>"))
        #expect(note.html.contains("He said \"stop\" \\ then &lt;b&gt;left&lt;/b&gt; &amp; went"))
        #expect(AppleNotesDestination(name: "Notes", folder: "  ").note(for: payload).folder == "Parola")

        let script = note.script
        #expect(script.contains(#"set folderName to "Talks \"2026\"""#))
        #expect(script.contains(#"He said \"stop\" \\ then"#))
        #expect(!script.contains(#"said "stop""#))
    }

    @Test("a kind from a newer build stays in the list beside Bear and Apple Notes")
    func unknownKindBesideNewOnes() throws {
        let bear = BearDestination(name: "Bear", autoSend: true, categories: [.meeting])
        let notes = AppleNotesDestination(name: "Notes", folder: "Work", body: ObsidianBodyOptions(transcript: false))
        let newer = DestinationRegistry.decode(kind: "evernote", config: .object(["id": .string("6C9C1E1E-0000-0000-0000-000000000009")]))
        let data = try JSONEncoder().encode([AnyDestination.bear(bear), .appleNotes(notes), newer])
        let restored = try JSONDecoder().decode([AnyDestination].self, from: data)
        guard restored.count == 3, case .bear(let bearBack) = restored[0], case .appleNotes(let notesBack) = restored[1],
              case .unsupported(let kind, _) = restored[2] else {
            Issue.record("unexpected list \(restored)")
            return
        }
        #expect(bearBack == bear && bearBack.categories == [.meeting] && bearBack.autoSend)
        #expect(notesBack.folder == "Work" && notesBack.body.transcript == false)
        #expect(kind == "evernote")
    }
}
