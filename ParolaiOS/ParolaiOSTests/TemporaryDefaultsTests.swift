import Foundation
import Testing

@Suite("Temporary defaults")
struct TemporaryDefaultsTests {
    @Test("discarding the suites removes their plists from disk")
    func discardRemovesThePlist() async throws {
        let name = TemporarySuites.register()
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.set("x", forKey: "key")
        let plist = TemporarySuites.plistURL(name)
        let written = await poll { FileManager.default.fileExists(atPath: plist.path) }
        #expect(written, "the suite never reached disk, so the test proves nothing")

        TemporarySuites.discard(name)

        let gone = await poll { !FileManager.default.fileExists(atPath: plist.path) }
        #expect(gone, "the plist is still on disk")
    }

    private func poll(until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}
