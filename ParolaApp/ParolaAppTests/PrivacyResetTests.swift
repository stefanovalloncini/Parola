import Foundation
import Testing
@testable import Parola

@Suite("Reset and ask again")
struct PrivacyResetTests {
    @Test("the live reset names this build's own bundle, and a launch without permission side effects never reaches tccutil")
    func liveResetNamesThisBundle() async {
        #expect(PrivacyReset.live.bundleID == Bundle.main.bundleIdentifier)
        #expect(PrivacyReset.forLaunch(sideEffects: []).bundleID == nil)
        #expect(await PrivacyReset.forLaunch(sideEffects: []).reset(.screenCapture) == false)
    }

    @Test("a reset runs tccutil for that one service and bundle")
    func resetsOneService() async {
        let runs = Runs()
        let reset = PrivacyReset(bundleID: "app.parola.ParolaApp.dev") { await runs.add($0) }
        #expect(await reset.reset(.audioCapture))
        #expect(await reset.reset(.screenCapture))
        #expect(await runs.all == [
            ["reset", "AudioCapture", "app.parola.ParolaApp.dev"],
            ["reset", "ScreenCapture", "app.parola.ParolaApp.dev"],
        ])
    }
}

private actor Runs {
    private(set) var all: [[String]] = []

    func add(_ arguments: [String]) -> Bool {
        all.append(arguments)
        return true
    }
}
