import Foundation
import Testing
@testable import Parola
import ParolaTestSupport

@Suite("MeetingDetector")
@MainActor
struct MeetingDetectorTests {
    // Both helpers are only touched from the @MainActor test body and the
    // @MainActor closures we hand to MeetingDetector. Single-threaded by isolation.
    final class Recorder: @unchecked Sendable {
        var calls: [String] = []
        var ends: [String] = []
    }

    final class Running: @unchecked Sendable {
        var apps: Set<String> = []
    }

    private func make(
        recorder: Recorder = Recorder(), quits: Recorder = Recorder(), running: Running = Running(),
        hostLookup: (@MainActor (String) async -> String?)? = nil
    ) -> MeetingDetector {
        let detector = MeetingDetector(
            onDetected: { name in recorder.calls.append(name) },
            onQuit: { name in quits.calls.append(name) },
            onCallEnded: { call, ending in quits.ends.append("\(call.bundleID):\(ending.quiet ? "quiet" : "loud")\(ending.quit ? ":quit" : "")") },
            runningApps: { running.apps },
            isSystemService: { $0 == "com.apple.MediaRemoteUIService" }
        )
        if let hostLookup { detector.hostLookup = hostLookup }
        detector.isEnabled = true
        return detector
    }

    @Test("fires for the same app go through every time; only a Not Now holds them back")
    func noDedup() {
        let recorder = Recorder()
        let detector = make(recorder: recorder)

        detector.fire(appName: "Zoom")
        detector.fire(appName: "Zoom")
        #expect(recorder.calls == ["Zoom", "Zoom"])

        detector.snooze(appName: "Zoom")
        detector.fire(appName: "Zoom")
        detector.fire(appName: "Microsoft Teams")
        #expect(recorder.calls == ["Zoom", "Zoom", "Microsoft Teams"])
    }

    @Test("disabled detector ignores fires and calls")
    func disabledDoesNothing() {
        let recorder = Recorder()
        let detector = make(recorder: recorder)
        detector.isEnabled = false

        detector.fire(appName: "Zoom")
        detector.startCall(bundleID: "us.zoom.xos", host: .given(host: nil))
        #expect(recorder.calls.isEmpty)
        #expect(detector.calls.isEmpty)
    }

    @Test("a meeting app that quits is let go, unless another copy of it still runs")
    func quitLetsTheAppGo() {
        let quits = Recorder()
        let running = Running()
        let detector = make(quits: quits, running: running)
        detector.fire(appName: "Microsoft Teams")

        running.apps = ["Microsoft Teams"]
        detector.quit(appName: "Microsoft Teams")
        #expect(quits.calls.isEmpty, "the new Teams still runs beside the classic one that quit")

        running.apps = []
        detector.quit(appName: "Microsoft Teams")
        #expect(quits.calls == ["Microsoft Teams"])
    }

    @Test("a call offers its app by name, and the app's next call is offered again once this one ends")
    func callsAreOfferedByName() {
        let recorder = Recorder()
        let quits = Recorder()
        let detector = make(recorder: recorder, quits: quits)

        detector.startCall(bundleID: "us.zoom.xos", host: .given(host: nil))
        #expect(recorder.calls == ["Zoom"])
        #expect(detector.calls.map(\.bundleID) == ["us.zoom.xos"])

        detector.endCall(bundleID: "us.zoom.xos", quiet: true)
        #expect(detector.calls.isEmpty)
        #expect(quits.calls == ["Zoom"], "the prompt and the Record items go with the call")
        #expect(quits.ends == ["us.zoom.xos:quiet"])

        detector.startCall(bundleID: "us.zoom.xos", host: .given(host: nil))
        #expect(recorder.calls == ["Zoom", "Zoom"])
    }

    @Test("Not Now silences an app until its call ends, and a call that ends is no Not Now")
    func snoozeLastsOneCall() {
        let recorder = Recorder()
        let detector = make(recorder: recorder)

        detector.startCall(bundleID: "us.zoom.xos", host: .given(host: nil))
        detector.snooze(appName: "Zoom")
        detector.fire(appName: "Zoom")
        #expect(recorder.calls == ["Zoom"], "a Not Now holds the app back for the rest of the call")

        detector.endCall(bundleID: "us.zoom.xos", quiet: true)
        detector.startCall(bundleID: "us.zoom.xos", host: .given(host: nil))
        #expect(recorder.calls == ["Zoom", "Zoom"], "the next call asks again")

        detector.endCall(bundleID: "us.zoom.xos", quiet: false)
        detector.startCall(bundleID: "us.zoom.xos", host: .given(host: nil))
        #expect(recorder.calls == ["Zoom", "Zoom", "Zoom"], "an end that wasn't a Not Now leaves nothing snoozed")
    }

    @Test("a browser call is named for the service its front tab shows, else for the browser")
    func browserCallsAreNamedByTheirTab() {
        let recorder = Recorder()
        let detector = make(recorder: recorder)

        detector.startCall(bundleID: "com.google.Chrome", host: .given(host: nil))
        detector.endCall(bundleID: "com.google.Chrome", quiet: true)
        detector.startCall(bundleID: "com.google.Chrome", host: .given(host: "example.org"))
        detector.endCall(bundleID: "com.google.Chrome", quiet: true)
        detector.startCall(bundleID: "com.google.Chrome", host: .given(host: "meet.google.com"))
        #expect(recorder.calls == ["Chrome", "Chrome", "Google Meet"])
        #expect(detector.calls.first?.isBrowser == true)
        #expect(detector.call(named: "Google Meet")?.bundleID == "com.google.Chrome")
    }

    @Test("the hosts that name a service, and no look-alike")
    func serviceNames() {
        #expect(MeetingDetector.serviceName(forHost: "meet.google.com") == "Google Meet")
        #expect(MeetingDetector.serviceName(forHost: "teams.microsoft.com") == "Microsoft Teams")
        #expect(MeetingDetector.serviceName(forHost: "teams.live.com") == "Microsoft Teams")
        #expect(MeetingDetector.serviceName(forHost: "teams.cloud.microsoft") == "Microsoft Teams")
        #expect(MeetingDetector.serviceName(forHost: "zoom.us") == "Zoom")
        #expect(MeetingDetector.serviceName(forHost: "us02web.zoom.us") == "Zoom")
        #expect(MeetingDetector.serviceName(forHost: "Acme.Webex.com") == "Webex")
        #expect(MeetingDetector.serviceName(forHost: "notzoom.us") == nil)
        #expect(MeetingDetector.serviceName(forHost: "zoom.us.example.org") == nil)
        #expect(MeetingDetector.serviceName(forHost: "meet.google.com.example.org") == nil)
        #expect(MeetingDetector.serviceName(forHost: "example.org") == nil)
    }

    @Test("a call that ends while its tab is being read offers nothing")
    func endedBeforeItWasNamed() async {
        let recorder = Recorder()
        let gate = AsyncGate()
        let detector = make(recorder: recorder, hostLookup: { _ in
            await gate.wait()
            return "meet.google.com"
        })

        detector.startCall(bundleID: "com.google.Chrome", host: .lookUp)
        let reading = await waitUntil { gate.hasWaiter }
        detector.endCall(bundleID: "com.google.Chrome", quiet: true)
        gate.open()
        await settle()

        #expect(reading)

        #expect(recorder.calls.isEmpty)
        #expect(detector.calls.isEmpty)
    }

    @Test("a lookup names the call once the tab has answered")
    func lookedUpHostNamesTheCall() async {
        let recorder = Recorder()
        let detector = make(recorder: recorder, hostLookup: { id in id == "com.google.Chrome" ? "meet.google.com" : nil })

        detector.startCall(bundleID: "com.google.Chrome", host: .lookUp)
        let named = await waitUntil { recorder.calls == ["Google Meet"] }

        #expect(named)
        #expect(detector.calls.first?.name == "Google Meet")
    }

    @Test("the apps using the microphone are listed with their call, and Parola's own processes never are")
    func micUsersAreListed() {
        let detector = make()

        detector.simulateStart(bundleID: "com.apple.VoiceMemos", host: nil)
        detector.simulateStart(bundleID: "us.zoom.xos", host: nil)
        #expect(detector.micUsers.map(\.bundleID) == ["us.zoom.xos", "com.apple.VoiceMemos"])
        #expect(detector.micUsers.map(\.watched) == [true, false])
        #expect(detector.micUsers.map(\.inCall) == [true, false])
        #expect(detector.calls.map(\.bundleID) == ["us.zoom.xos"], "an app that isn't watched never starts a call")

        detector.simulateEnd(bundleID: "us.zoom.xos", playing: false)
        #expect(detector.micUsers.map(\.bundleID) == ["com.apple.VoiceMemos"])
        detector.simulateQuit(bundleID: "com.apple.VoiceMemos")
        #expect(detector.micUsers.isEmpty)
    }

    @Test("a system service that keeps input running is left out of the list")
    func systemServicesAreNotListed() {
        let detector = make()

        detector.simulateStart(bundleID: "com.apple.MediaRemoteUIService", host: nil)
        detector.simulateStart(bundleID: "com.apple.VoiceMemos", host: nil)

        #expect(detector.micUsers.map(\.bundleID) == ["com.apple.VoiceMemos"])
    }

    @Test("turning detection off drops the calls and the list")
    func offClearsEverything() {
        let detector = make()
        detector.simulateStart(bundleID: "us.zoom.xos", host: nil)

        detector.isEnabled = false

        #expect(detector.calls.isEmpty)
        #expect(detector.micUsers.isEmpty)
    }

    @Test("knownMeetingApps maps the supported bundle IDs, and no browser is among them")
    func knownAppsMapping() {
        let known = MeetingDetector.knownMeetingApps
        #expect(known["us.zoom.xos"] == "Zoom")
        #expect(known["com.microsoft.teams2"] == "Microsoft Teams")
        #expect(known["com.microsoft.teams"] == "Microsoft Teams")
        #expect(known["com.google.Meet"] == "Google Meet")
        #expect(known["com.tinyspeck.slackmacgap"] == "Slack")
        #expect(known["net.whatsapp.WhatsApp"] == "WhatsApp")
        #expect(known["com.apple.FaceTime"] == "FaceTime")
        #expect(known["org.whispersystems.signal-desktop"] == "Signal")
        #expect(MeetingDetector.bundleIDs(forAppName: "Telegram").count == 3)
        #expect(Set(known.keys).isDisjoint(with: MeetingDetector.knownBrowsers.keys))
        #expect(MeetingDetector.knownBrowsers["com.google.Chrome"] == "Chrome")
        #expect(MeetingDetector.knownBrowsers["com.apple.Safari"] == "Safari")
    }
}

/// Parks a caller until the test opens it.
@MainActor
private final class AsyncGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    var hasWaiter: Bool { continuation != nil }

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}
