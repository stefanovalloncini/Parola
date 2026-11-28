import Testing
import Foundation
@testable import ParolaCore

@Suite("Library search phrases")
struct LibrarySearchPhraseTests {
    @Test("quotes, curly quotes, an unclosed quote and an empty pair")
    func parsing() {
        #expect(LibrarySearchQuery("\"weekly sync\"").phrases == ["weekly sync"])
        #expect(LibrarySearchQuery("\u{201C}weekly   sync\u{201D}").phrases == ["weekly sync"])
        #expect(LibrarySearchQuery("\"weekly sync").phrases == ["weekly sync"])
        #expect(LibrarySearchQuery("\"\" budget").phrases.isEmpty)
        let mixed = LibrarySearchQuery("\"weekly sync\" budget")
        #expect(mixed.phrases == ["weekly sync"])
        #expect(mixed.plain.split(separator: " ").map(String.init) == ["budget"])
        #expect(LibrarySearchQuery("weekly sync").plain == "weekly sync")
        #expect(LibrarySearchQuery("weekly sync").findText == "weekly sync")
        #expect(mixed.findText == "weekly sync")
    }

    private func makeIndex() async -> (LibrarySearchIndex, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-phrase-\(UUID().uuidString)", isDirectory: true)
        let index = LibrarySearchIndex(indexDirectory: directory, saveDebounce: .seconds(60))
        let now = Date()
        await index.index(id: "exact", title: "Notes", text: "We held the Weekly Sync on Monday and agreed the budget.",
            boundaries: [LibrarySearchIndex.SegmentBoundary(textOffset: 0, seconds: 3)], createdAt: now)
        await index.index(id: "apart", title: "Notes", text: "The weekly review and the monthly sync are separate.", createdAt: now)
        await index.index(id: "accent", title: "Notes", text: "Un caffè Sync, poi il Café Noir è finito.", createdAt: now)
        await index.index(id: "split", title: "Weekly", text: "Sync happens every Monday.", createdAt: now)
        await index.index(id: "title", title: "Weekly sync", text: "Nothing else.", createdAt: now)
        return (index, directory)
    }

    @Test("a phrase matches only words that stand together, in order")
    func phraseNeedsAdjacency() async {
        let (index, directory) = await makeIndex()
        defer { try? FileManager.default.removeItem(at: directory) }

        let ids = await index.search("\"weekly sync\"").map(\.entryID)
        #expect(Set(ids) == ["exact", "title"])
        #expect(await index.search("\"sync weekly\"").isEmpty)
        #expect(Set(await index.search("weekly sync").map(\.entryID)) == ["exact", "apart", "split", "title"])
    }

    @Test("a phrase split across the title and the transcript does not match")
    func titleAndBodyStayApart() async {
        let (index, directory) = await makeIndex()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(!(await index.search("\"weekly sync\"").map(\.entryID)).contains("split"))
    }

    @Test("case and accents do not matter")
    func foldsCaseAndAccents() async {
        let (index, directory) = await makeIndex()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(await index.search("\"cafe noir\"").map(\.entryID) == ["accent"])
        #expect(await index.search("\"CAFÉ NOIR\"").map(\.entryID) == ["accent"])
    }

    @Test("a quoted phrase and a plain word both have to match")
    func mixedQuery() async {
        let (index, directory) = await makeIndex()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(await index.search("\"weekly sync\" budget").map(\.entryID) == ["exact"])
        #expect(await index.search("\"weekly sync\" nonexistentword").isEmpty)
    }

    @Test("the snippet and the first hit stand on the whole phrase")
    func snippetShowsPhrase() async throws {
        let (index, directory) = await makeIndex()
        defer { try? FileManager.default.removeItem(at: directory) }

        let match = try #require(await index.search("\"weekly sync\"").first { $0.entryID == "exact" })
        let marked = match.highlights.map { range in
            let characters = Array(match.snippet)
            return String(characters[range.start..<(range.start + range.length)])
        }
        #expect(marked == ["Weekly Sync"])
        #expect(match.firstHit?.textOffset == 12)
    }

    @Test("an unclosed quote reads as closed and an empty pair is ignored")
    func edges() async {
        let (index, directory) = await makeIndex()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(Set(await index.search("\"weekly sync").map(\.entryID)) == ["exact", "title"])
        #expect(await index.search("\"\"").isEmpty)
        #expect(await index.search("\"\" budget").map(\.entryID) == ["exact"])
    }
}
