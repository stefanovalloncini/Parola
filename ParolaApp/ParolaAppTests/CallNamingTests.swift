import Foundation
import Testing
import os
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Naming a browser call")
struct CallNamingTests {
    private let asked = OSAllocatedUnfairLock(initialState: 0)
    private let scripts = OSAllocatedUnfairLock(initialState: 0)

    private func resolver(granted: Bool) -> BrowserURLResolver {
        let asked = asked
        let scripts = scripts
        return BrowserURLResolver(
            automationPermitted: { _ in asked.withLock { $0 += 1 }; return granted },
            runScript: { _ in scripts.withLock { $0 += 1 }; return "https://meet.google.com/abc-defg-hij" },
            isRunning: { _ in true }
        )
    }

    @Test("without the grant the script never runs, and the browser's tab stays unread")
    func noGrantNoScript() async {
        let url = await resolver(granted: false).currentURLIfAllowed(for: "com.google.Chrome")

        #expect(url == nil)
        #expect(asked.withLock { $0 } == 1)
        #expect(scripts.withLock { $0 } == 0)
    }

    @Test("a browser the resolver doesn't script isn't even asked about")
    func unscriptedBrowser() async {
        let url = await resolver(granted: true).currentURLIfAllowed(for: "com.vivaldi.Vivaldi")

        #expect(url == nil)
        #expect(asked.withLock { $0 } == 0)
        #expect(scripts.withLock { $0 } == 0)
    }

    @Test("with the grant, meet.google.com names the call Google Meet")
    func grantedHostNamesTheCall() async {
        let resolver = resolver(granted: true)
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("call-naming"))
        model.meetingDetector.isEnabled = true
        model.meetingDetector.hostLookup = { await resolver.currentURLIfAllowed(for: $0)?.host }

        model.meetingDetector.startCall(bundleID: "com.google.Chrome", host: .lookUp)
        let named = await waitUntil { model.meetingDetectedApp == "Google Meet" }

        #expect(named)
        #expect(model.meetingDetector.calls.first?.name == "Google Meet")
        #expect(scripts.withLock { $0 } == 1)
    }

    @Test("without the grant the call takes the browser's name")
    func ungrantedCallTakesTheBrowsersName() async {
        let resolver = resolver(granted: false)
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("call-naming-denied"))
        model.meetingDetector.isEnabled = true
        model.meetingDetector.hostLookup = { await resolver.currentURLIfAllowed(for: $0)?.host }

        model.meetingDetector.startCall(bundleID: "com.google.Chrome", host: .lookUp)
        let named = await waitUntil { model.meetingDetectedApp == "Chrome" }

        #expect(named)
        #expect(AppModel.callStartedTitle(for: "Chrome") == "Call started in Chrome")
        #expect(AppModel.callStartedTitle(for: "Google Meet") == "Google Meet call started")
        #expect(scripts.withLock { $0 } == 0)
    }
}
