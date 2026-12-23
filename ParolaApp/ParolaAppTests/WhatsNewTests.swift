import Foundation
import ParolaCore
import Testing
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("What's New after an update")
struct WhatsNewTests {
    private static let pages = ["1.9.0", "1.10.0"].map { version in
        WhatsNewPage(version: version, lines: [WhatsNewLine(symbol: "waveform", title: "Line", text: "Text.")])
    }

    private func launch(_ version: String, _ defaults: UserDefaults, usedBefore: Bool = true) -> WhatsNewController {
        WhatsNewController(
            defaults: defaults, version: version, pages: Self.pages, features: .all, usedBefore: usedBefore, suppressed: false
        )
    }

    /// A launch as the app makes it, with the introduction deciding whether Parola was used before.
    private func appLaunch(_ defaults: UserDefaults, mode: AppBootstrap.Mode = .normal) -> IntroductionController {
        IntroductionController(defaults: defaults, mode: mode, showsInTestMode: false, version: "999.0.0", environment: [:])
    }

    @Test("an update tells its newest page once; a launch that couldn't show it leaves it for the next")
    func shownOnceAfterAnUpdate() {
        let defaults = temporaryDefaults()
        #expect(launch("1.8.0", defaults).owed == nil)
        #expect(launch("1.10.1", defaults).owed?.version == "1.10.0")

        let next = launch("1.10.1", defaults)
        next.showOwed()
        #expect(next.page?.version == "1.10.0")
        next.close()
        next.showOwed()
        #expect(next.page == nil)

        #expect(launch("1.10.1", defaults).owed == nil)
        #expect(launch("1.10.2", defaults).owed == nil)
    }

    @Test("a first install is told nothing, then or after its introduction; a Parola in use before the page existed is")
    func onlyAnUpdate() {
        let new = temporaryDefaults()
        let first = appLaunch(new)
        #expect(first.isPresented)
        #expect(first.whatsNew.owed == nil)
        first.finish()
        #expect(appLaunch(new).whatsNew.owed == nil)

        let used = temporaryDefaults()
        used.set(true, forKey: "introductionComplete")
        #expect(appLaunch(used, mode: .test).whatsNew.owed == nil)
        #expect(used.object(forKey: WhatsNewController.toldKey) == nil)
        #expect(appLaunch(used).whatsNew.owed != nil)
    }

    @Test("a downgrade is told nothing, and neither is the way back up")
    func downgradeTellsNothing() {
        let defaults = temporaryDefaults()
        launch("1.10.0", defaults).showOwed()
        #expect(launch("1.9.0", defaults).owed == nil)
        #expect(launch("1.10.0", defaults).owed == nil)
    }
}
