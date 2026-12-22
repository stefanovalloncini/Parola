import AppKit
import Foundation
import ParolaCore

/// Knows which apps are in a call: an app that keeps the microphone on and plays sound. Opening or switching to an app says nothing.
@Observable
@MainActor
final class MeetingDetector {
    nonisolated static let knownMeetingApps: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams2": "Microsoft Teams",
        "com.microsoft.teams": "Microsoft Teams",
        "Cisco-Systems.Spark": "Webex",
        "com.cisco.webexmeetingsapp": "Webex",
        "com.cisco.webex.meetings": "Webex",
        "com.google.Meet": "Google Meet",
        "com.tinyspeck.slackmacgap": "Slack",
        "com.hnc.Discord": "Discord",
        "net.whatsapp.WhatsApp": "WhatsApp",
        "org.whispersystems.signal-desktop": "Signal",
        "ru.keepcoder.Telegram": "Telegram",
        "org.telegram.desktop": "Telegram",
        "com.tdesktop.Telegram": "Telegram",
        "com.tencent.meeting": "Tencent Meeting",
        "com.tencent.tencentmeeting": "VooV Meeting",
        "com.apple.FaceTime": "FaceTime",
    ]

    /// Browsers stay out of `knownMeetingApps`, which sorts and offers meeting apps; a Chrome ID covers Beta, Dev, Canary and the helpers by prefix.
    nonisolated static let knownBrowsers: [String: String] = [
        "com.apple.Safari": "Safari",
        "com.apple.SafariTechnologyPreview": "Safari",
        "com.google.Chrome": "Chrome",
        "company.thebrowser.Browser": "Arc",
        "company.thebrowser.dia": "Dia",
        "com.brave.Browser": "Brave",
        "com.microsoft.edgemac": "Edge",
        "org.mozilla.firefox": "Firefox",
        "org.mozilla.firefoxdeveloperedition": "Firefox",
        "org.mozilla.nightly": "Firefox",
        "com.vivaldi.Vivaldi": "Vivaldi",
        "com.operasoftware.Opera": "Opera",
        "com.kagi.kagimacOS": "Orion",
        "app.zen-browser.zen": "Zen",
    ]

    nonisolated static var watchedIDs: Set<String> {
        Set(knownMeetingApps.keys).union(knownBrowsers.keys)
    }

    nonisolated static func bundleIDs(forAppName name: String) -> Set<String> {
        Set(knownMeetingApps.filter { $0.value == name }.keys)
    }

    nonisolated static func isBrowserName(_ name: String) -> Bool {
        knownBrowsers.values.contains(name)
    }

    nonisolated static func displayName(forWatched id: String) -> String? {
        knownMeetingApps[id] ?? knownBrowsers[id]
    }

    /// The service a browser's front tab shows, from its host alone.
    nonisolated static func serviceName(forHost host: String) -> String? {
        let host = host.lowercased()
        func covers(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if host == "meet.google.com" { return "Google Meet" }
        if ["teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft"].contains(host) { return "Microsoft Teams" }
        if covers("zoom.us") { return "Zoom" }
        if covers("webex.com") { return "Webex" }
        return nil
    }

    /// A call in progress. `bundleID` is the watched ID of the app that holds it; a browser call is named for its service once the front tab says which.
    struct Call: Equatable, Sendable {
        let bundleID: String
        var name: String
        let isBrowser: Bool
        let serial: Int
        var startedAt = Date()
    }

    /// An app that keeps the microphone on right now, for the Record Meetings pane.
    struct MicUser: Equatable, Sendable, Identifiable {
        let bundleID: String
        let name: String
        let watched: Bool
        let inCall: Bool
        var id: String { bundleID }
    }

    /// How a call ended: `quiet` when its app plays nothing, `quit` when the app itself went away.
    struct Ending: Equatable, Sendable {
        var quiet: Bool
        var quit = false
    }

    private(set) var calls: [Call] = []
    private(set) var micUsers: [MicUser] = []

    var isEnabled: Bool {
        didSet {
            DefaultsStore.current.set(isEnabled, for: .meetingDetectorEnabled)
            guard oldValue != isEnabled else { return }
            if isEnabled {
                startWatching()
            } else {
                stopWatching()
                calls = []
                rawMicUsers = []
                micUsers = []
                snoozedApps = []
                onDisabled()
            }
        }
    }

    @ObservationIgnored private let onDetected: @MainActor (String) -> Void
    @ObservationIgnored private let onQuit: @MainActor (String) -> Void
    @ObservationIgnored private let onCallStarted: @MainActor (Call) -> Void
    @ObservationIgnored private let onCallEnded: @MainActor (Call, Ending) -> Void
    @ObservationIgnored private let onDisabled: @MainActor () -> Void
    @ObservationIgnored private let runningApps: @MainActor () -> Set<String>
    @ObservationIgnored private let appName: @MainActor (String) -> String?
    @ObservationIgnored private let isSystemService: @MainActor (String) -> Bool
    @ObservationIgnored private var snoozedApps: Set<String> = []
    @ObservationIgnored private var rawMicUsers: [CallActivity.Owner] = []
    @ObservationIgnored private var callSerial = 0
    @ObservationIgnored private var watchesForReal = false
    @ObservationIgnored private var watcher: CallWatcher?
    @ObservationIgnored private var terminationToken: (any NSObjectProtocol)?
    /// The host of a browser's front tab, when Parola may already read it; nil in a launch that never watches.
    @ObservationIgnored var hostLookup: @MainActor (String) async -> String? = { _ in nil }

    /// Re-reads the enabled flag after a settings reset or import.
    func reloadFromDefaults() {
        isEnabled = DefaultsStore.current.bool(.meetingDetectorEnabled)
    }

    init(
        onDetected: @escaping @MainActor (String) -> Void,
        onQuit: @escaping @MainActor (String) -> Void = { _ in },
        onCallStarted: @escaping @MainActor (Call) -> Void = { _ in },
        onCallEnded: @escaping @MainActor (Call, Ending) -> Void = { _, _ in },
        onDisabled: @escaping @MainActor () -> Void = {},
        runningApps: @escaping @MainActor () -> Set<String> = { MeetingDetector.runningMeetingApps() },
        appName: @escaping @MainActor (String) -> String? = { MeetingDetector.runningAppName(forBundleID: $0) },
        isSystemService: @escaping @MainActor (String) -> Bool = { MeetingDetector.runsFromSystemLibrary(bundleID: $0) }
    ) {
        self.onDetected = onDetected
        self.onQuit = onQuit
        self.onCallStarted = onCallStarted
        self.onCallEnded = onCallEnded
        self.onDisabled = onDisabled
        self.runningApps = runningApps
        self.appName = appName
        self.isSystemService = isSystemService
        self.isEnabled = DefaultsStore.current.bool(.meetingDetectorEnabled)
    }

    isolated deinit {
        watcher?.stop()
        if let terminationToken { NSWorkspace.shared.notificationCenter.removeObserver(terminationToken) }
    }

    // MARK: - Watching

    /// Only a launch that watches for calls for real calls this; a sandbox and a test host never listen to Core Audio.
    func beginWatching() {
        watchesForReal = true
        hostLookup = { bundleID in await BrowserURLResolver.shared.currentURLIfAllowed(for: bundleID)?.host }
        if isEnabled { startWatching() }
    }

    private func startWatching() {
        guard watchesForReal, watcher == nil else { return }
        let watcher = CallWatcher(watched: Self.watchedIDs) { [weak self] events, users, quit in
            self?.apply(events, users, quit: quit)
        }
        self.watcher = watcher
        watcher.start()
        if terminationToken == nil {
            terminationToken = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
            ) { [weak self] note in
                guard let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier else { return }
                Task { @MainActor in self?.applicationTerminated(bundleID) }
            }
        }
    }

    private func stopWatching() {
        watcher?.stop()
        watcher = nil
        if let terminationToken { NSWorkspace.shared.notificationCenter.removeObserver(terminationToken) }
        terminationToken = nil
    }

    private func apply(_ events: [CallTracker.Event], _ users: [CallActivity.Owner]?, quit: Bool) {
        if let users {
            rawMicUsers = users
            publishMicUsers()
        }
        for event in events {
            switch event {
            case .started(let id): startCall(bundleID: id, host: .lookUp)
            case .ended(let id, let quiet): endCall(bundleID: id, ending: Ending(quiet: quiet, quit: quit))
            }
        }
    }

    private func applicationTerminated(_ bundleID: String) {
        guard let id = CallActivity.watchedID(covering: bundleID, in: Self.watchedIDs) else { return }
        let stillRunning = NSWorkspace.shared.runningApplications.contains { app in
            !app.isTerminated && app.bundleIdentifier.map { CallActivity.watchedID(covering: $0, in: [id]) != nil } == true
        }
        guard !stillRunning else { return }
        guard let watcher else { return endCall(bundleID: id, ending: Ending(quiet: true, quit: true)) }
        watcher.quit(id)
    }

    // MARK: - Calls

    enum Naming {
        case lookUp
        case given(host: String?)
    }

    func call(named name: String) -> Call? {
        calls.last { $0.name == name }
    }

    /// A watched app's call began. A meeting app is offered by its name; a browser by the service its front tab shows, else by its own name.
    func startCall(bundleID: String, host: Naming) {
        guard isEnabled, Self.displayName(forWatched: bundleID) != nil, !calls.contains(where: { $0.bundleID == bundleID }) else { return }
        callSerial += 1
        let isBrowser = Self.knownBrowsers[bundleID] != nil
        let call = Call(bundleID: bundleID, name: Self.displayName(forWatched: bundleID) ?? bundleID, isBrowser: isBrowser, serial: callSerial)
        calls.append(call)
        publishMicUsers()
        ParolaLog.notice(.audioCapture, "a call started in \(WatchedAppToken(bundleID: bundleID))")
        onCallStarted(call)
        guard isBrowser else { return fire(appName: call.name) }
        switch host {
        case .given(let host):
            nameBrowserCall(call, host: host)
        case .lookUp:
            Task { @MainActor [weak self] in
                guard let self else { return }
                let host = await self.hostLookup(bundleID)
                self.nameBrowserCall(call, host: host)
            }
        }
    }

    /// Nothing is offered for a call that ended while its tab was read.
    private func nameBrowserCall(_ call: Call, host: String?) {
        guard let index = calls.firstIndex(where: { $0.serial == call.serial }) else { return }
        if let host, let service = Self.serviceName(forHost: host) { calls[index].name = service }
        fire(appName: calls[index].name)
    }

    func endCall(bundleID: String, quiet: Bool) {
        endCall(bundleID: bundleID, ending: Ending(quiet: quiet))
    }

    /// A call that ends takes its prompt and its Record items away; that is no Not Now.
    func endCall(bundleID: String, ending: Ending) {
        guard let index = calls.firstIndex(where: { $0.bundleID == bundleID }) else { return }
        let call = calls.remove(at: index)
        if !calls.contains(where: { $0.name == call.name }) { snoozedApps.remove(call.name) }
        publishMicUsers()
        ParolaLog.notice(.audioCapture, "a call ended in \(WatchedAppToken(bundleID: bundleID))")
        onQuit(call.name)
        onCallEnded(call, ending)
    }

    /// Offers the app by its name; calls and the tests that stand for them both come through here.
    func fire(appName: String) {
        guard isEnabled, !snoozedApps.contains(appName) else { return }
        onDetected(appName)
    }

    /// Declining the prompt mutes that app until its call ends.
    func snooze(appName: String) {
        snoozedApps.insert(appName)
    }

    func isSnoozed(appName: String) -> Bool {
        snoozedApps.contains(appName)
    }

    /// An app that quit ends its calls and takes back what it offered, unless another copy of it still runs; its next call is offered again.
    func quit(appName: String) {
        guard !runningApps().contains(appName) else { return }
        snoozedApps.remove(appName)
        let ended = calls.filter { $0.name == appName }
        calls.removeAll { $0.name == appName }
        if !ended.isEmpty { publishMicUsers() }
        onQuit(appName)
        for call in ended { onCallEnded(call, Ending(quiet: true, quit: true)) }
    }

    // MARK: - Using the microphone

    private func publishMicUsers() {
        let inCall = Set(calls.map(\.bundleID))
        let users = rawMicUsers.filter { $0.isWatched || !isSystemService($0.bundleID) }.map { owner in
            MicUser(
                bundleID: owner.bundleID,
                name: Self.displayName(forWatched: owner.bundleID) ?? appName(owner.bundleID) ?? owner.bundleID,
                watched: owner.isWatched,
                inCall: inCall.contains(owner.bundleID)
            )
        }
        .sorted { lhs, rhs in
            if lhs.inCall != rhs.inCall { return lhs.inCall }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        if users != micUsers { micUsers = users }
    }

    // MARK: - Test mode

    /// Test mode only: the app holds the microphone and its call starts at once, named from `host` for a browser.
    func simulateStart(bundleID: String, host: String?) {
        if !rawMicUsers.contains(where: { $0.bundleID == bundleID }) {
            rawMicUsers.append(CallActivity.Owner(bundleID: bundleID, isWatched: Self.displayName(forWatched: bundleID) != nil))
        }
        publishMicUsers()
        startCall(bundleID: bundleID, host: .given(host: host))
    }

    func simulateEnd(bundleID: String, playing: Bool) {
        rawMicUsers.removeAll { $0.bundleID == bundleID }
        endCall(bundleID: bundleID, ending: Ending(quiet: !playing))
        publishMicUsers()
    }

    func simulateQuit(bundleID: String) {
        rawMicUsers.removeAll { $0.bundleID == bundleID }
        endCall(bundleID: bundleID, ending: Ending(quiet: true, quit: true))
        publishMicUsers()
    }

    /// The name its call goes by, else the one the app shows.
    func name(forBundleID bundleID: String) -> String {
        calls.first { $0.bundleID == bundleID }?.name ?? Self.displayName(forWatched: bundleID) ?? appName(bundleID) ?? bundleID
    }

    // MARK: - Machine reads

    /// The known meeting apps running now, by name — empty under the unit-test host, so no test depends on what's running on the machine.
    static func runningMeetingApps(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Set<String> {
        guard !TestHostSandbox.isTestHost(environment) else { return [] }
        return Set(NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, let bundleID = app.bundleIdentifier else { return nil }
            return knownMeetingApps[bundleID]
        })
    }

    static func runningAppName(forBundleID bundleID: String) -> String? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName
    }

    // The menu bar's Now Playing waveform taps the playing app and Core Audio reports that as input, all day.
    static func runsFromSystemLibrary(bundleID: String) -> Bool {
        let path = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.bundleURL?.path
        return path?.hasPrefix("/System/Library/") ?? false
    }
}
