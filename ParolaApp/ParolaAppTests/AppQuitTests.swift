import AppKit
import Testing
@testable import Parola

@MainActor
private final class FireCount {
    var count = 0
}

@MainActor
@Suite("App quit")
struct AppQuitTests {
    static let modalPanel = CFRunLoopMode(rawValue: RunLoop.Mode.modalPanel.rawValue as CFString)

    @Test("a quit's backstop is a main run-loop timer in the modal-panel mode AppKit waits in, set for its delay, and fires once")
    func backstopIsAModalPanelTimer() {
        let fired = FireCount()
        let armed = Date()

        let timer = QuitBackstop.timer(after: .seconds(3)) { fired.count += 1 }
        defer { timer.invalidate() }

        #expect(CFRunLoopContainsTimer(CFRunLoopGetMain(), unsafeBitCast(timer, to: CFRunLoopTimer.self), Self.modalPanel))
        #expect(timer.fireDate.timeIntervalSince(armed) >= 3)
        #expect(timer.fireDate.timeIntervalSinceNow <= 3)
        #expect(fired.count == 0)
        timer.fire()
        #expect(fired.count == 1)
        #expect(!timer.isValid, "it never fires a second time")
    }
}
