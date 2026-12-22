#if os(macOS)
import Foundation
import Testing
import os
@testable import ParolaCore

@Suite("Whole-Mac tap switch")
struct WholeMacTapSwitchTests {
    @Test("with nothing stored the switch is off, and a whole-Mac take and captions run on screen capture, never on a tap")
    func offBuildsNoTap() async throws {
        let name = "whole-mac-tap-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let off = WholeMacTap.isEnabled(in: defaults)
        #expect(!off)
        #expect(LiveAudioSourceFactory.makeSystem(targetBundleIDs: [], wholeMacTap: off) { _ in [41] } is SystemAudioSource)
        #expect(LiveAudioSourceFactory.makeSystem(targetBundleIDs: []) { _ in [41] } is SystemAudioSource)
        for captions in [CaptionCaptureEnvironment.live(clock: ContinuousClock(), wholeMacTap: off), .live(clock: ContinuousClock())] {
            #expect(!captions.wholeMacTap)
            #expect(captions.makeSystemSource { _ in } is SystemAudioSource)
        }
    }

    @Test("with the switch on both take the tap first, and a named app keeps its own")
    @available(macOS 14.2, *)
    func onTapsTheWholeMac() throws {
        let name = "whole-mac-tap-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: WholeMacTap.enabledKey)
        let on = WholeMacTap.isEnabled(in: defaults)
        #expect(LiveAudioSourceFactory.makeSystem(targetBundleIDs: [], wholeMacTap: on) { _ in [41] } is SystemMixAudioSource)
        #expect(LiveAudioSourceFactory.makeSystem(targetBundleIDs: ["us.zoom.xos"], wholeMacTap: on) { _ in [41] } is ProcessTapAudioSource)
        let captions = CaptionCaptureEnvironment.live(clock: ContinuousClock(), wholeMacTap: on)
        #expect(captions.wholeMacTap)
        #expect(captions.makeSystemSource { _ in } is SystemMixAudioSource)
    }
}

@Suite("System audio route")
struct SystemAudioRouteTests {
    @Test("a tap first; the screen route only when the tap can't come up, and never past a refused System Audio Recording")
    func routeTable() {
        let tapFailed = ParolaError.captureUnavailable(FixedFailureText.systemAudioDidNotStart)
        let rows: [(tapAvailable: Bool, permission: SystemAudioRecordingPermission, tapError: (any Error)?, route: SystemAudioRoute, row: String)] = [
            (true, .granted, nil, .tap, "tap available"),
            (true, .undetermined, nil, .tap, "asked, the answer unreadable"),
            (true, .denied, nil, .refuse, "permission denied"),
            (true, .granted, tapFailed, .screenCapture, "tap fails"),
            (true, .undetermined, tapFailed, .screenCapture, "tap fails, the answer unreadable"),
            (true, .denied, tapFailed, .refuse, "tap fails with the permission denied"),
            (true, .granted, CancellationError(), .fail, "cancelled"),
            (true, .granted, CocoaError(.fileWriteNoPermission), .fail, "the file can't be written"),
            (false, .denied, nil, .screenCapture, "no taps on this macOS"),
        ]
        for row in rows {
            let route = SystemAudioRoute.choose(tapAvailable: row.tapAvailable, permission: row.permission, tapError: row.tapError)
            #expect(route == row.route, "\(row.row)")
        }
    }
}

@Suite("System mix source")
struct SystemMixAudioSourceTests {
    private static let tapFailed = ParolaError.captureUnavailable(FixedFailureText.systemAudioDidNotStart)

    @Test("a tap that comes up is the route, writing to the source's own meter, and the screen route is never built")
    func tapComesUp() async throws {
        let routes = Routes(tap: .up)
        let source = routes.source()
        try await source.start()
        let tap = try #require(routes.taps.first)
        #expect(routes.screens.isEmpty)
        #expect(tap.levelMeter === source.levelMeter)
        let url = try await source.prepare()
        #expect(url == tap.url)
    }

    @Test("a tap that can't come up is dropped and the screen route takes over, with the meter, the tee and both end hooks")
    func tapFailureFallsBack() async throws {
        let routes = Routes(tap: .fails(Self.tapFailed))
        let source = routes.source()
        await source.setTee { _ in }
        await source.whenCaptureEnds {}
        await source.whenWriteFails { _ in }
        try await source.start()
        await source.setPaused(true)

        let tap = try #require(routes.taps.first)
        let screen = try #require(routes.screens.first)
        #expect(await tap.cancels == 1)
        #expect(await !tap.hasTee, "an abandoned tap feeds the take's tee no more")
        #expect(await screen.starts == 1)
        #expect(screen.levelMeter === source.levelMeter)
        #expect(await screen.hasTee)
        #expect(await screen.hasEndHandler)
        #expect(await screen.hasWriteFailHandler)
        #expect(await screen.pauses == [true])
        #expect(await tap.pauses.isEmpty)
        let url = try await source.prepare()
        #expect(url == screen.url)
    }

    @Test("a tap that is built but won't start hands over to screen capture before the take begins, with no reconnect waited for", .timeLimit(.minutes(1)))
    @available(macOS 14.2, *)
    func tapThatWontStartFallsBack() async throws {
        let fake = FakeTapDevice(startFailsFrom: 1)
        let screens = OSAllocatedUnfairLock<[FakeRoute]>(initialState: [])
        let source = SystemMixAudioSource(
            permissions: CapturePermissionCheck(screenRecordingGranted: { true }, tapStatus: { .granted }, probeTapConsent: {}),
            makeTap: { _ in fake.source(clock: TestClock()) },
            makeScreenCapture: { meter in
                let screen = FakeRoute(levelMeter: meter, start: .up)
                screens.withLock { $0.append(screen) }
                return screen
            }
        )
        try await source.start()
        #expect(fake.starts == 1)
        #expect(fake.released == [201])
        let screen = try #require(screens.withLock { $0 }.first)
        let url = try await source.prepare()
        #expect(url == screen.url)
    }

    @Test("with System Audio Recording refused nothing is built or asked, and the refusal names that permission")
    func refusedBuildsNothing() async {
        let routes = Routes(tap: .up, permission: .denied)
        let source = routes.source()
        let error = await Self.startError(of: source)
        #expect(Self.captureText(error) == FixedFailureText.systemAudioRecordingNotAllowed)
        #expect(routes.taps.isEmpty)
        #expect(routes.screens.isEmpty)
        #expect(routes.probes == 0)
    }

    @Test("a tap that fails once System Audio Recording reads as refused goes no further than the refusal")
    func refusedDuringTheTapIsNoFallback() async {
        let routes = Routes(tap: .fails(Self.tapFailed), permission: .granted, permissionOnceTapped: .denied)
        let source = routes.source()
        let error = await Self.startError(of: source)
        #expect(Self.captureText(error) == FixedFailureText.systemAudioRecordingNotAllowed)
        #expect(routes.screens.isEmpty)
    }

    @Test("a permission macOS hasn't asked about is asked once, before the tap")
    func undeterminedAsksOnce() async throws {
        let routes = Routes(tap: .up, permission: .undetermined, permissionOnceAsked: .granted)
        let source = routes.source()
        try await source.start()
        #expect(routes.probes == 1)
        #expect(routes.taps.count == 1)
    }

    @Test("a tap start that takes long stays on the tap, however long, and never builds the screen route")
    func slowTapStaysOnTheTap() async throws {
        let gate = UninterruptibleGate()
        let routes = Routes(tap: .parks(gate))
        let source = routes.source()
        let starting = GuardedTask { try await source.start() }
        await gate.arrivals.wait(atLeast: 1, "the tap to start")
        gate.open()
        try await starting.value("the tap's start to return")
        let tap = try #require(routes.taps.first)
        #expect(routes.screens.isEmpty)
        #expect(await tap.cancels == 0)
        let url = try await source.prepare()
        #expect(url == tap.url)
    }

    @Test("a cancel while the tap starts cancels it, and nothing else is built")
    func cancelDuringTheTap() async throws {
        let gate = UninterruptibleGate()
        let routes = Routes(tap: .parks(gate))
        let source = routes.source()
        let starting = GuardedTask { try await source.start() }
        await gate.arrivals.wait(atLeast: 1, "the tap to start")
        await source.cancel()
        gate.open()
        await #expect(throws: CancellationError.self) { try await starting.value("the start to return") }
        let tap = try #require(routes.taps.first)
        #expect(await tap.cancels >= 1)
        #expect(routes.screens.isEmpty)
    }

    private static func startError(of source: SystemMixAudioSource) async -> (any Error)? {
        do {
            try await source.start()
            return nil
        } catch {
            return error
        }
    }

    private static func captureText(_ error: (any Error)?) -> String? {
        guard case ParolaError.captureUnavailable(let text)? = error as? ParolaError else { return nil }
        return text
    }
}

/// A route as the mix source drives it: it starts, fails or parks as told, and keeps what reached it.
private actor FakeRoute: LiveAudioSource {
    enum Start: Sendable {
        case up
        case fails(any Error)
        case parks(UninterruptibleGate)
    }

    nonisolated let levelMeter: LevelMeter
    nonisolated let url = URL(fileURLWithPath: "/dev/null/\(UUID().uuidString).wav")
    private let behaviour: Start
    private(set) var starts = 0
    private(set) var cancels = 0
    private(set) var pauses: [Bool] = []
    private(set) var hasTee = false
    private(set) var hasEndHandler = false
    private(set) var hasWriteFailHandler = false

    init(levelMeter: LevelMeter, start: Start) {
        self.levelMeter = levelMeter
        behaviour = start
    }

    func start() async throws {
        starts += 1
        switch behaviour {
        case .up: return
        case .fails(let error): throw error
        case .parks(let gate): await gate.wait()
        }
    }

    func prepare() async throws -> URL { url }
    func inFlightURL() async -> URL? { url }
    func cancel() async { cancels += 1 }
    func setPaused(_ paused: Bool) async { pauses.append(paused) }
    func setTee(_ tee: (@Sendable ([Float]) -> Void)?) async { hasTee = tee != nil }
    func whenCaptureEnds(_ handler: @escaping @Sendable () -> Void) async { hasEndHandler = true }
    func whenWriteFails(_ handler: @escaping @Sendable (String) -> Void) async { hasWriteFailHandler = true }
}

/// The two routes a mix source can build, and the System Audio Recording answers it reads.
private final class Routes: Sendable {
    private struct State {
        var taps: [FakeRoute] = []
        var screens: [FakeRoute] = []
        var probes = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let tapStart: FakeRoute.Start
    private let permission: SystemAudioRecordingPermission
    private let permissionOnceAsked: SystemAudioRecordingPermission?
    private let permissionOnceTapped: SystemAudioRecordingPermission?

    init(
        tap: FakeRoute.Start, permission: SystemAudioRecordingPermission = .granted,
        permissionOnceAsked: SystemAudioRecordingPermission? = nil, permissionOnceTapped: SystemAudioRecordingPermission? = nil
    ) {
        tapStart = tap
        self.permission = permission
        self.permissionOnceAsked = permissionOnceAsked
        self.permissionOnceTapped = permissionOnceTapped
    }

    var taps: [FakeRoute] { state.withLock { $0.taps } }
    var screens: [FakeRoute] { state.withLock { $0.screens } }
    var probes: Int { state.withLock { $0.probes } }

    func source() -> SystemMixAudioSource {
        SystemMixAudioSource(
            permissions: CapturePermissionCheck(
                screenRecordingGranted: { false },
                tapStatus: { [self] in status() },
                probeTapConsent: { [self] in state.withLock { $0.probes += 1 } }
            ),
            makeTap: { [self] meter in
                let tap = FakeRoute(levelMeter: meter, start: tapStart)
                state.withLock { $0.taps.append(tap) }
                return tap
            },
            makeScreenCapture: { [self] meter in
                let screen = FakeRoute(levelMeter: meter, start: .up)
                state.withLock { $0.screens.append(screen) }
                return screen
            }
        )
    }

    private func status() -> SystemAudioRecordingPermission {
        state.withLock { state in
            if !state.taps.isEmpty, let permissionOnceTapped { return permissionOnceTapped }
            if state.probes > 0, let permissionOnceAsked { return permissionOnceAsked }
            return permission
        }
    }
}
#endif
