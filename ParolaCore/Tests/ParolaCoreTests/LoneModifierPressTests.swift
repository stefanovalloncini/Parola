import Foundation
import Testing
@testable import ParolaDictation

@Suite("Lone modifier press")
struct LoneModifierPressTests {
    private let down = Date(timeIntervalSinceReferenceDate: 1_000)

    private func at(_ seconds: TimeInterval) -> Date { down.addingTimeInterval(seconds) }

    @Test("a clean hold sends nothing before the timer, then a press stamped at key-down, then a release on key-up", arguments: [DictationMode.pushToTalk, .hybrid])
    func cleanHold(mode: DictationMode) {
        var press = LoneModifierPress(mode: mode)

        #expect(press.apply(.cleanKeyDown, at: down) == [.startTimer])
        #expect(press.apply(.timerFired, at: at(LoneModifierPress.armDelay)) == [.send(.press, at: down)])
        #expect(press.apply(.keyUp, at: at(2)) == [.send(.release, at: at(2))])
        #expect(press.isIdle)
    }

    @Test("another key, a second modifier or a click withdraws the press, and only inside the first second")
    func otherInputWithdrawsThePress() {
        var early = LoneModifierPress(mode: .pushToTalk)
        _ = early.apply(.cleanKeyDown, at: down)
        #expect(early.apply(.otherInput, at: at(0.1)) == [.stopTimer])
        #expect(early.apply(.timerFired, at: at(LoneModifierPress.armDelay)).isEmpty, "a late timer sends nothing")
        #expect(early.apply(.keyUp, at: at(0.4)).isEmpty)
        #expect(early.isIdle)

        var sent = LoneModifierPress(mode: .pushToTalk)
        _ = sent.apply(.cleanKeyDown, at: down)
        _ = sent.apply(.timerFired, at: at(LoneModifierPress.armDelay))
        #expect(sent.apply(.otherInput, at: at(0.6)) == [.send(.cancel, at: at(0.6))])
        #expect(sent.apply(.otherInput, at: at(0.7)).isEmpty, "one cancel only")
        #expect(sent.apply(.keyUp, at: at(0.9)).isEmpty, "no release follows a cancel")
        #expect(sent.isIdle)

        var committed = LoneModifierPress(mode: .hybrid)
        _ = committed.apply(.cleanKeyDown, at: down)
        _ = committed.apply(.timerFired, at: at(LoneModifierPress.armDelay))
        #expect(committed.apply(.otherInput, at: at(LoneModifierPress.commitAfter)).isEmpty)
        #expect(committed.apply(.keyUp, at: at(3)) == [.send(.release, at: at(3))])
    }

    @Test("a clean tap sends press then release in toggle and hybrid, nothing in push to talk, and toggle never starts the timer")
    func cleanTap() {
        var toggle = LoneModifierPress(mode: .toggle)
        #expect(toggle.apply(.cleanKeyDown, at: down).isEmpty, "toggle sends nothing while the key is down")
        #expect(toggle.apply(.keyUp, at: at(0.8)) == [.send(.press, at: down), .send(.release, at: at(0.8))])

        var hybrid = LoneModifierPress(mode: .hybrid)
        _ = hybrid.apply(.cleanKeyDown, at: down)
        #expect(hybrid.apply(.keyUp, at: at(0.1)) == [.stopTimer, .send(.press, at: down), .send(.release, at: at(0.1))])

        var pushToTalk = LoneModifierPress(mode: .pushToTalk)
        _ = pushToTalk.apply(.cleanKeyDown, at: down)
        #expect(pushToTalk.apply(.keyUp, at: at(0.1)) == [.stopTimer])

        var spoiled = LoneModifierPress(mode: .toggle)
        _ = spoiled.apply(.cleanKeyDown, at: down)
        #expect(spoiled.apply(.keyUp, at: at(0.1), pressAllowed: { false }).isEmpty, "a press that may not start is spoiled, not sent")
    }
}
