import SwiftUI
import Testing
@testable import Parola

@MainActor
@Suite("Streaming reveal")
struct StreamingRevealTests {

    @Test("the words that just arrived are dimmed, the rest are not")
    func freshTailIsDimmed() {
        let text = StreamingReveal.attributed(settled: "already there ", fresh: "just now")
        #expect(String(text.characters) == "already there just now")
        let runs = Array(text.runs)
        #expect(runs.count == 2)
        #expect(runs[0].foregroundColor == DS.Color.primaryText)
        #expect(runs[1].foregroundColor == DS.Color.primaryText.opacity(0.5))
    }

    @Test("settled text on its own is one run")
    func emptyFreshIsOneRun() {
        let text = StreamingReveal.attributed(settled: "already there", fresh: "")
        #expect(String(text.characters) == "already there")
        let runs = Array(text.runs)
        #expect(runs.count == 1)
        #expect(runs[0].foregroundColor == DS.Color.primaryText)
    }

    @Test("a reveal that has not started yet is empty")
    func emptyReveal() {
        let text = StreamingReveal.attributed(settled: "", fresh: "")
        #expect(String(text.characters).isEmpty)
    }

    @Test("a partial's own settle lights up the words it added")
    func settleLightsUpFreshWords() {
        var reveal = LiveTextReveal()
        reveal.show("one two")
        reveal.settle()
        reveal.show("one two three")
        #expect(Array(reveal.text.runs).count == 2)
        #expect(reveal.settles("one two three"))
        reveal.settle()
        #expect(String(reveal.text.characters) == "one two three")
        #expect(Array(reveal.text.runs).count == 1)
        #expect(!reveal.settles("one two three"))
    }

    @Test("a settle meant for an older partial leaves the newer one alone")
    func staleSettleDoesNothing() {
        var reveal = LiveTextReveal()
        reveal.show("one")
        reveal.show("one two")
        #expect(!reveal.settles("one"))
        #expect(String(reveal.text.characters) == "one two")
    }

    @Test("a partial that adds nothing new has nothing to settle")
    func unchangedPartialHasNothingToSettle() {
        var reveal = LiveTextReveal()
        reveal.show("one two")
        reveal.settle()
        reveal.show("one two")
        #expect(!reveal.settles("one two"))
    }

    @Test("the pane holds the last stretch of a long run's words")
    func longRunKeepsItsTail() {
        var reveal = LiveTextReveal()
        let words = (0..<2000).map { "w\($0)" }.joined(separator: " ")
        reveal.show(words)
        #expect(reveal.text.characters.count <= LiveTextReveal.windowChars)
        #expect(String(reveal.text.characters).hasSuffix("w1999"))
    }
}
