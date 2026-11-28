import AppKit
import Foundation
import ParolaSpeech
import Testing
@testable import Parola

@MainActor
@Suite("Read Aloud environment")
struct ReadAloudEnvironmentTests {
    @Test("the test host gets the silent environment even for a normal launch that asks for the real system")
    func testHostStaysSilent() {
        let bootstrap = AppBootstrap(mode: .normal, sideEffects: BootstrapSideEffect.all, filePicker: TestFilePicker())

        let environment = ReadAloudEnvironment.make(for: bootstrap)

        #expect(environment.mockVoice != nil)
    }

    @Test("a sandbox reading with real voices still plays into the offline output, with the Now Playing fake and its own sleep notices")
    func realVoicesStaySilent() throws {
        let bootstrap = try #require(AppBootstrap.test(from: ["Parola", "--test-mode", "--real-voices"]))
        #expect(bootstrap.readsWithRealVoices)

        let environment = ReadAloudEnvironment.realVoicesSilently()

        #expect(try environment.sink() is PumpedOfflineSink)
        #expect(environment.nowPlaying() is RecordingNowPlaying)
        #expect(environment.systemNotifications() !== NSWorkspace.shared.notificationCenter)
        #expect(environment.mockVoice == nil)
    }

    @Test("a voice change only marks the list stale; the next read re-reads it once")
    func staleInventory() {
        let inventory = StaleVoiceInventory()
        var refreshes = 0

        inventory.refreshIfStale { refreshes += 1 }
        #expect(refreshes == 0)

        inventory.markStale()
        inventory.markStale()
        #expect(refreshes == 0)

        inventory.refreshIfStale { refreshes += 1 }
        inventory.refreshIfStale { refreshes += 1 }
        #expect(refreshes == 1)
    }

    @Test("a list read when the renderer is built is fresh, so an earlier activation costs no second read")
    func freshAfterBuild() {
        let inventory = StaleVoiceInventory()
        var refreshes = 0

        inventory.markStale()
        inventory.markFresh()
        inventory.refreshIfStale { refreshes += 1 }

        #expect(refreshes == 0)
    }
}
