import Testing
@testable import Parola
import ParolaCore

@Suite("Pace of a run's lines")
struct LinePacerTests {
    private func burst(_ from: Int, _ count: Int) -> [LiveLine] {
        (from..<from + count).map { LiveLine(start: Double($0) * 4, text: "line \($0)") }
    }

    @Test("a burst comes out evenly until the next one is due")
    func burstIsSpread() {
        var pacer = LinePacer()
        var out: [(time: Double, line: LiveLine)] = []
        for tick in 0..<160 {
            let time = Double(tick) * 0.25
            if tick % 40 == 0 { pacer.arrived(burst(tick / 40 * 30, 30), at: time) }
            out += pacer.due(at: time).map { (time, $0) }
        }
        #expect(out.map(\.line) == burst(0, 120))
        // From the third burst on the run's own rhythm is known: ten seconds, so no wait is longer than one of them.
        let late = out.filter { $0.time >= 20 }.map(\.time)
        let gaps = zip(late, late.dropFirst()).map { $1 - $0 }
        #expect((gaps.max() ?? 0) <= 4)
        #expect(Dictionary(grouping: late, by: { $0 }).values.map(\.count).max() ?? 0 <= 3)
    }

    @Test("lines come out in spoken order, whatever order they arrived in")
    func spokenOrder() {
        var pacer = LinePacer()
        pacer.arrived(burst(10, 5) + burst(0, 5), at: 0)
        #expect(pacer.due(at: 60) == burst(0, 5) + burst(10, 5))
        #expect(pacer.isEmpty)
    }

    @Test("a steady engine is followed without a queue building up")
    func steadyEngine() {
        var pacer = LinePacer()
        var shown = 0
        for tick in 0..<400 {
            let time = Double(tick) * 0.25
            if tick % 2 == 0 { pacer.arrived(burst(tick / 2, 1), at: time) }
            shown += pacer.due(at: time).count
        }
        #expect(shown >= 195)
    }
}
