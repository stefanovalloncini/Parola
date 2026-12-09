import Foundation
import SwiftUI
import Testing
import ParolaCore
@testable import Parola

@Suite("Library grid rules")
struct LibraryGridRulesTests {
    private typealias Rules = LibraryGridRules
    private typealias Selection = LibraryGridRules.Selection

    /// Pinned a b, then Today c d e f g, then May h: at three across, rows [a b] [c d e] [f g] [h].
    private let layout = LibraryGridLayout(sections: [["a", "b"], ["c", "d", "e", "f", "g"], ["h"]], columns: 3)

    private func on(_ id: String) -> Selection {
        Selection(selected: [id], cursor: id, anchor: id)
    }

    private func key(_ key: Rules.Key, _ modifiers: EventModifiers = [], from state: Selection) -> Rules.Action {
        Rules.action(for: key, modifiers: modifiers, state: state, layout: layout)
    }

    private func lands(_ key: Rules.Key, _ modifiers: EventModifiers = [], from state: Selection) -> Set<String>? {
        guard case .select(let next) = self.key(key, modifiers, from: state) else { return nil }
        return next.selected
    }

    @Test("columns follow the width, 220 pt a card at least, and never fewer than one")
    func columnCount() {
        #expect(Rules.columnCount(contentWidth: 772) == 3)
        #expect(Rules.columnCount(contentWidth: 684) == 3)
        #expect(Rules.columnCount(contentWidth: 683) == 2)
        #expect(Rules.columnCount(contentWidth: 552) == 2)
        #expect(Rules.columnCount(contentWidth: 452) == 2)
        #expect(Rules.columnCount(contentWidth: 451) == 1)
        #expect(Rules.columnCount(contentWidth: 0) == 1)
        #expect(Rules.columnCount(contentWidth: .infinity) == 1)
        #expect(Rules.cardWidth(contentWidth: 772, columns: 3) == CGFloat(772 - 24) / 3)
    }

    @Test("a column-wide pane holds three cards and the narrowest window two")
    func columnsAtTheExtremes() {
        #expect(Rules.columnCount(contentWidth: EntryRowMetrics.shelfWidth(paneWidth: 1_500)) == 3)
        #expect(Rules.columnCount(contentWidth: EntryRowMetrics.shelfWidth(paneWidth: 920 - 240)) == 2)
        #expect(Rules.columnCount(contentWidth: EntryRowMetrics.shelfWidth(paneWidth: 920 - 320)) == 2)
    }

    @Test("each date group starts a row of its own, and the reading order runs row by row")
    func rowsFollowTheSections() {
        #expect(layout.rows == [["a", "b"], ["c", "d", "e"], ["f", "g"], ["h"]])
        #expect(layout.order == ["a", "b", "c", "d", "e", "f", "g", "h"])
        #expect(layout.rowID(containing: "g") == Rules.rowID(firstEntry: "f"))
        #expect(layout.rowID(containing: "gone") == nil)
        #expect(LibraryGridLayout(sections: [], columns: 3).rows.isEmpty)
        #expect(LibraryGridLayout(sections: [["a", "b"]], columns: 0).rows == [["a"], ["b"]])
    }

    @Test("a click chooses one card, ⌘ adds or takes away one, and Escape clears")
    func clickAndCommandClick() {
        var state = Rules.click("d", modifiers: [], in: Selection(), layout: layout)
        #expect(state == on("d"))
        state = Rules.click("g", modifiers: .command, in: state, layout: layout)
        #expect(state.selected == ["d", "g"] && state.cursor == "g" && state.anchor == "g")
        state = Rules.click("d", modifiers: .command, in: state, layout: layout)
        #expect(state.selected == ["g"] && state.cursor == "d")
        #expect(key(.escape, from: state) == .select(Selection(selected: [], cursor: "d", anchor: "d")))
        #expect(key(.escape, from: Selection(cursor: "d")) == .none, "nothing selected leaves Escape to the page")
        #expect(Rules.clickOutside(state) == Selection(selected: [], cursor: "d", anchor: nil))
    }

    @Test("⇧-click selects the run from the anchor in reading order, across rows and groups; ⌘⇧ adds it")
    func shiftClick() {
        let state = Rules.click("b", modifiers: [], in: Selection(), layout: layout)
        let run = Rules.click("f", modifiers: .shift, in: state, layout: layout)
        #expect(run.selected == ["b", "c", "d", "e", "f"] && run.anchor == "b" && run.cursor == "f")
        let back = Rules.click("a", modifiers: .shift, in: run, layout: layout)
        #expect(back.selected == ["a", "b"], "a second ⇧-click replaces the run, from the same anchor")
        let added = Rules.click("h", modifiers: .command, in: back, layout: layout)
        let both = Rules.click("g", modifiers: [.command, .shift], in: added, layout: layout)
        #expect(both.selected == ["a", "b", "g", "h"])
        let fresh = Rules.click("e", modifiers: .shift, in: Selection(), layout: layout)
        #expect(fresh == on("e"), "with no anchor ⇧-click picks one card")
    }

    @Test("Left and Right walk the reading order across rows and stop at the ends")
    func leftAndRight() {
        #expect(lands(.right, from: on("e")) == ["f"])
        #expect(lands(.left, from: on("c")) == ["b"])
        #expect(lands(.left, from: on("a")) == ["a"])
        #expect(lands(.right, from: on("h")) == ["h"])
    }

    @Test("Up and Down keep the column, take the last card of a shorter row, and stop at the top and bottom")
    func upAndDown() {
        #expect(lands(.down, from: on("a")) == ["c"])
        #expect(lands(.down, from: on("e")) == ["g"], "the row under is shorter")
        #expect(lands(.down, from: on("g")) == ["h"])
        #expect(lands(.up, from: on("e")) == ["b"])
        #expect(lands(.up, from: on("h")) == ["f"])
        #expect(lands(.up, from: on("a")) == ["a"])
        #expect(lands(.down, from: on("h")) == ["h"])
        let twoAcross = LibraryGridLayout(sections: [["a", "b", "c", "d", "e"]], columns: 2)
        let down = Rules.action(for: .down, modifiers: [], state: on("b"), layout: twoAcross)
        #expect(down == .select(on("d")), "the column count is the grid's, not a fixed three")
    }

    @Test("with nothing selected an arrow picks the card the keyboard was on, else the first")
    func arrowsWithNothingSelected() {
        #expect(lands(.down, from: Selection()) == ["a"])
        #expect(lands(.left, from: Selection(cursor: "e")) == ["e"])
        #expect(lands(.up, from: Selection(cursor: "gone")) == ["a"])
        #expect(Rules.action(for: .down, modifiers: [], state: Selection(), layout: LibraryGridLayout(sections: [], columns: 3)) == .none)
    }

    @Test("⇧ with an arrow stretches the run from the anchor; other modifiers leave the arrows alone")
    func shiftArrows() {
        guard case .select(let first) = key(.right, .shift, from: on("d")) else { Issue.record("no selection"); return }
        #expect(first.selected == ["d", "e"] && first.anchor == "d" && first.cursor == "e")
        guard case .select(let second) = key(.down, .shift, from: first) else { Issue.record("no selection"); return }
        #expect(second.selected == ["d", "e", "f", "g"], "down from e lands on g, the last of the shorter row")
        #expect(lands(.up, .shift, from: second) == ["d"], "up from g, in the second column, is d: the anchor itself")
        #expect(key(.right, .command, from: on("d")) == .none)
        #expect(key(.down, .option, from: on("d")) == .none)
    }

    @Test("Home, End and the page keys scroll and leave the selection where it is")
    func scrollKeys() {
        #expect(key(.home, from: on("e")) == .scroll(.top))
        #expect(key(.end, from: on("e")) == .scroll(.bottom))
        #expect(key(.pageDown, from: on("e")) == .scroll(.pageDown))
        #expect(key(.pageUp, from: Selection()) == .scroll(.pageUp))
        #expect(key(.end, .shift, from: on("e")) == .none)
    }

    @Test("Return opens the one selected card, ⌥Return in a window of its own; several open nothing")
    func returnOpens() {
        #expect(key(.return, from: on("c")) == .open("c", inNewWindow: false))
        #expect(key(.return, .option, from: on("c")) == .open("c", inNewWindow: true))
        #expect(key(.return, from: Selection(selected: ["c", "d"], cursor: "d")) == .none)
        #expect(key(.return, from: Selection()) == .none)
        #expect(key(.return, .command, from: on("c")) == .none)
    }

    @Test("Delete takes the selection in reading order; ⌘A selects every card")
    func deleteAndSelectAll() {
        #expect(key(.delete, from: Selection(selected: ["g", "a", "d"], cursor: "g")) == .delete(["a", "d", "g"]))
        #expect(key(.delete, from: Selection()) == .none)
        #expect(key(.selectAll, from: on("e")) == .select(Selection(selected: Set(layout.order), cursor: "e", anchor: "a")))
        #expect(key(.selectAll, from: Selection()) == .select(Selection(selected: Set(layout.order), cursor: "a", anchor: "a")))
    }

    @Test("a selection made in the list or by a reveal moves the keyboard to its first card")
    func externalSelection() {
        let state = Selection(selected: ["c", "d"], cursor: "d", anchor: "c")
        #expect(Rules.synced(state, to: ["c", "d"], layout: layout) == state)
        #expect(Rules.synced(state, to: ["d", "g"], layout: layout) == Selection(selected: ["d", "g"], cursor: "d", anchor: "d"))
        #expect(Rules.synced(state, to: ["h", "f"], layout: layout) == Selection(selected: ["f", "h"], cursor: "f", anchor: "f"))
        #expect(Rules.synced(state, to: [], layout: layout) == Selection(selected: [], cursor: "d", anchor: "d"))
    }

    @Test("type-select finds the first title that starts with the letters typed, and a pause starts again")
    func typeSelect() {
        let titles = ["a": "Standup", "b": "Weekly review", "c": "Écoles", "d": "week plan", "e": "Interview",
                      "f": "Call", "g": "Weekend", "h": "Budget"]
        let title = { (id: String) in titles[id] ?? "" }
        var typed = Rules.TypeSelect()
        let start = Date(timeIntervalSince1970: 1_000)
        #expect(Rules.typeSelectMatch(typed.add("w", at: start), in: layout, title: title) == "b")
        #expect(Rules.typeSelectMatch(typed.add("e", at: start + 0.3), in: layout, title: title) == "b")
        #expect(Rules.typeSelectMatch(typed.add("e", at: start + 0.6), in: layout, title: title) == "b")
        #expect(Rules.typeSelectMatch(typed.add("k ", at: start + 0.9), in: layout, title: title) == "d")
        #expect(Rules.typeSelectMatch(typed.add("e", at: start + 3), in: layout, title: title) == "c", "a pause starts a new word, and É matches e")
        #expect(Rules.typeSelectMatch("weeke", in: layout, title: title) == "g")
        #expect(Rules.typeSelectMatch("zz", in: layout, title: title) == nil)
    }

    @Test("type-select takes plain letters and a space inside a word, never a command or an arrow")
    func typeSelectKeys() {
        var typed = Rules.TypeSelect()
        #expect(typed.takes("w", modifiers: []))
        #expect(typed.takes("W", modifiers: .shift))
        #expect(!typed.takes(" ", modifiers: []), "a space on its own")
        _ = typed.add("w", at: Date())
        #expect(typed.takes(" ", modifiers: []))
        #expect(!typed.takes("a", modifiers: .command))
        #expect(!typed.takes("\u{F700}", modifiers: []))
        #expect(!typed.takes("\r", modifiers: []))
    }

    @Test("VoiceOver hears the one card the keyboard chose, or how many are selected")
    func announcement() {
        let manifest = ParolaDocument.Manifest(
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), originalAudioName: "a.m4a", title: "Standup",
            modelName: "stub", language: "en", durationSeconds: 60
        )
        let row = LibraryRowDisplay(entry: LibraryEntry(id: "a", bundleURL: URL(fileURLWithPath: "/tmp/LibraryGridRulesTests/a.parola"), manifest: manifest))
        #expect(Rules.announcement(count: 0, only: nil) == nil)
        #expect(Rules.announcement(count: 1, only: row) == LibraryRowFormat.spokenLabel(for: row, detail: [""]))
        #expect(Rules.announcement(count: 3, only: nil, locale: Locale(identifier: "en")) == "3 selected")
    }

    @Test("a row the keyboard moves to scrolls out from under the pinned title, or up from the bottom edge, and no further")
    func revealShift() {
        let row = CGRect(x: 0, y: 500, width: 772, height: 150)
        #expect(Rules.revealShift(row: row, visibleTop: 400, visibleBottom: 900) == 0)
        #expect(Rules.revealShift(row: row, visibleTop: 548, visibleBottom: 1_048) == -48, "under a 48 pt title pinned at the top")
        #expect(Rules.revealShift(row: row, visibleTop: 100, visibleBottom: 600) == 50)
        #expect(Rules.revealShift(row: row, visibleTop: 100, visibleBottom: 200) == 400, "taller than the space: its top")
    }

    @Test("Home and End go to the ends; a page keeps some of the last in view and stops at the ends")
    func scrollTops() {
        func top(_ target: Rules.Scroll, from current: CGFloat) -> CGFloat {
            Rules.scrollTop(target, current: current, visibleHeight: 600, contentHeight: 5_000, overlap: 56)
        }
        #expect(top(.top, from: 1_200) == 0)
        #expect(top(.bottom, from: 0) == 4_400)
        #expect(top(.pageDown, from: 1_000) == 1_544)
        #expect(top(.pageUp, from: 1_000) == 456)
        #expect(top(.pageUp, from: 100) == 0)
        #expect(top(.pageDown, from: 4_200) == 4_400)
        #expect(Rules.scrollTop(.bottom, current: 0, visibleHeight: 600, contentHeight: 300, overlap: 56) == 0)
    }
}
