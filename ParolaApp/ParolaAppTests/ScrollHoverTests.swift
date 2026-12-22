import CoreGraphics
import Testing
@testable import Parola

@MainActor
@Suite("Hover in a scrolling list")
struct ScrollHoverTests {
    private final class Row {
        var states: [Bool] = []
    }

    private let hover = ScrollHover(rest: .milliseconds(30))

    private func report(_ inside: Bool, _ part: ScrollHover.Part = .card, of id: Int, _ row: Row) {
        hover.report(inside, on: part, of: id) { row.states.append($0) }
    }

    @Test("a row lights and lets go at once while the list stands still")
    func litAtRest() {
        let row = Row()
        report(true, of: 1, row)
        report(false, of: 1, row)
        #expect(row.states == [true, false])
    }

    @Test("rows a scroll carries past the pointer never light, and the one it stops on does")
    func onlyTheLastRowLights() async {
        let rows = (0..<5).map { _ in Row() }
        for (id, row) in rows.enumerated() {
            hover.scrolled()
            report(true, of: id, row)
            if id < 4 { report(false, of: id, row) }
        }
        #expect(!rows.contains { !$0.states.isEmpty })
        await waitUntil { rows[4].states == [true] }
        #expect(!rows.dropLast().contains { !$0.states.isEmpty })
        #expect(!hover.isMoving)
    }

    @Test("a lit row lets go as soon as a scroll takes it from under the pointer")
    func litRowLetsGoMidScroll() {
        let row = Row()
        report(true, of: 1, row)
        hover.scrolled()
        report(false, of: 1, row)
        #expect(row.states == [true, false])
    }

    @Test("a row the list dropped without a word lets go when the pointer reaches another")
    func droppedRowLetsGo() {
        let dropped = Row()
        let next = Row()
        report(true, .speaker, of: 1, dropped)
        report(true, of: 2, next)
        #expect(dropped.states == [true, false])
        #expect(next.states == [true])
        #expect(!hover.isOnSpeaker)
    }

    @Test("the pointer counts as on a speaker's name before the name lights")
    func speakerKnownMidScroll() {
        let name = Row()
        hover.scrolled()
        report(true, .speaker, of: 1, name)
        #expect(name.states.isEmpty)
        #expect(hover.isOnSpeaker)
        report(false, .speaker, of: 1, name)
        #expect(!hover.isOnSpeaker)
    }

    @Test("a pointer moved right after a scroll lights the row it reaches at once")
    func movedPointerDoesNotWait() {
        let row = Row()
        var place = CGPoint(x: 10, y: 10)
        hover.pointer = { place }
        hover.scrolled()
        report(true, of: 1, row)
        #expect(row.states.isEmpty)
        report(false, of: 1, row)
        place.y = 60
        report(true, of: 2, row)
        #expect(row.states == [true])
        #expect(hover.isMoving)
    }
}
