import Foundation
import Testing
@testable import ParolaCore

@Suite("Take notepad")
struct TakeNotepadTests {
    @Test("what is typed after the entry took the notes is still to save, a line emptied since as a blank one")
    func laterChangesAreUnsaved() {
        var pad = TakeNotepad()
        let (half, dropped) = (UUID(), UUID())
        pad.write(half, text: "Call Ma", at: 3)
        pad.write(dropped, text: "Never mind", at: 5)
        #expect(pad.handOver().map(\.text) == ["Call Ma", "Never mind"])
        #expect(pad.takeUnsaved().isEmpty)

        pad.write(half, text: "Call Marta", at: 9)
        pad.write(dropped, text: "", at: 9)
        pad.settle()
        pad.write(dropped, text: "Never mind", at: 9)
        let late = pad.takeUnsaved()

        #expect(pad.lines == [TakeNote(id: half, time: 3, text: "Call Marta")])
        #expect(late.first { $0.id == half }?.text == "Call Marta")
        #expect(late.first { $0.id == dropped }?.text == "")
        pad.keepUnsaved(late)
        #expect(Set(pad.takeUnsaved().map(\.id)) == [half, dropped])
    }

    @Test("a line break loses no words: what follows it is a line of its own with the same time")
    func breaksKeepEveryWord() throws {
        var pad = TakeNotepad()
        let (first, last) = (UUID(), UUID())
        pad.write(first, text: "Budget\n\nHiring", at: 12)
        pad.write(last, text: "Later", at: 20)

        let caret = pad.splitLine(first)

        #expect(pad.lines.map(\.text) == ["Budget", "Hiring", "Later"])
        #expect(pad.lines.map(\.time) == [12, 12, 20])
        #expect(caret == pad.lines[1].id)
        pad.write(last, text: "Later\n", at: 21)
        #expect(pad.splitLine(last) == nil)
        #expect(pad.text(of: last) == "Later")
        #expect(Set(pad.takeUnsaved().map(\.text)) == ["Budget", "Hiring", "Later"])
    }
}
