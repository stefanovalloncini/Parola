import Foundation
import Testing
import ParolaCore
@testable import Parola

@Suite("Library selection rules")
struct LibrarySelectionRulesTests {
    private func row(_ id: String) -> LibraryListItem {
        let manifest = ParolaDocument.Manifest(originalAudioName: "\(id).m4a", modelName: "stub", language: "en")
        let entry = LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/LibrarySelectionRulesTests/\(id).parola"), manifest: manifest)
        return .entry(LibraryRowDisplay(entry: entry))
    }

    private var items: [LibraryListItem] {
        [.header(id: "today", title: "Today"), row("a"), row("b"), .header(id: "older", title: "Older"), row("c"), row("d")]
    }

    @Test("a change of rows keeps only what is still shown")
    func hiddenRowsDropOut() {
        #expect(LibrarySelectionRules.kept(["a", "c", "gone"], shown: ["a", "b", "c"]) == ["a", "c"])
        #expect(LibrarySelectionRules.kept(["a", "b"], shown: ["c"]).isEmpty)
    }

    @Test("deleting a row selects the one after it, else the one before")
    func nextAfterDelete() {
        let order = ["a", "b", "c", "d"]
        #expect(LibrarySelectionRules.nextAfterRemoving(["b"], in: order) == "c")
        #expect(LibrarySelectionRules.nextAfterRemoving(["d"], in: order) == "c")
        #expect(LibrarySelectionRules.nextAfterRemoving(["a"], in: order) == "b")
    }

    @Test("deleting several rows selects the one after the last, else the last one left")
    func nextAfterBulkDelete() {
        let order = ["a", "b", "c", "d", "e"]
        #expect(LibrarySelectionRules.nextAfterRemoving(["b", "c"], in: order) == "d")
        #expect(LibrarySelectionRules.nextAfterRemoving(["a", "c"], in: order) == "d")
        #expect(LibrarySelectionRules.nextAfterRemoving(["d", "e"], in: order) == "c")
        #expect(LibrarySelectionRules.nextAfterRemoving(["a", "e"], in: order) == "d")
    }

    @Test("deleting every row, or none shown, selects nothing")
    func nothingLeft() {
        #expect(LibrarySelectionRules.nextAfterRemoving(["a", "b"], in: ["a", "b"]) == nil)
        #expect(LibrarySelectionRules.nextAfterRemoving(["x"], in: ["a", "b"]) == nil)
        #expect(LibrarySelectionRules.nextAfterRemoving(["a"], in: []) == nil)
    }

    @Test("the table's writes keep entries only, and Select All takes the shelf too")
    func tableWrites() {
        let shelf = ["s1", "s2"]
        #expect(LibraryListItem.selection(from: ["b", "header/today", "page/top"], items: items, shelf: shelf) == ["b"])
        #expect(LibraryListItem.selection(from: ["a", "b", "c"], items: items, shelf: shelf) == ["a", "b", "c"])
        let all: Set<String> = ["a", "b", "c", "d", "header/today", "header/older"]
        #expect(LibraryListItem.selection(from: all, items: items, shelf: shelf) == ["a", "b", "c", "d", "s1", "s2"])
        #expect(LibraryListItem.selection(from: all, items: items, shelf: []) == ["a", "b", "c", "d"])
    }

    @Test("the shelf's tiles lead the order the page shows")
    func entryOrder() {
        #expect(LibraryListItem.entryOrder(of: items, shelf: ["s1", "s2"]) == ["s1", "s2", "a", "b", "c", "d"])
        #expect(LibraryListItem.entryOrder(of: [], shelf: []).isEmpty)
    }
}
