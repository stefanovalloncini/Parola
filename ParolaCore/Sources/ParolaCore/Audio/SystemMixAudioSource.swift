#if os(macOS)
import Foundation

/// How a whole-Mac capture comes up: a tap needs only System Audio Recording, screen capture needs Screen Recording.
enum SystemAudioRoute: Equatable, Sendable {
    case tap
    case screenCapture
    /// No other permission is asked for instead.
    case refuse
    /// A cancel or a file that can't be written: the error goes back as it is.
    case fail

    /// `tapError` is how building the tap failed, when it was tried; only a capture failure hands over to the screen route.
    static func choose(tapAvailable: Bool, permission: SystemAudioRecordingPermission, tapError: (any Error)? = nil) -> SystemAudioRoute {
        guard tapAvailable else { return .screenCapture }
        if permission == .denied { return .refuse }
        guard let tapError else { return .tap }
        if case ParolaError.captureUnavailable = tapError { return .screenCapture }
        return .fail
    }
}

/// Records everything the Mac plays except Parola's own audio, into a 16 kHz mono Float32 WAV or to a sink. It comes up on a
/// Core Audio tap, which needs only System Audio Recording, and on ScreenCaptureKit only when a tap can't be built or started;
/// with System Audio Recording refused it fails with ``FixedFailureText/systemAudioRecordingNotAllowed`` and starts nothing.
@available(macOS 13.0, *)
public actor SystemMixAudioSource: LiveAudioSource {
    typealias MakeRoute = @Sendable (LevelMeter) -> any LiveAudioSource

    public nonisolated let levelMeter = LevelMeter()
    private let permissions: CapturePermissionCheck
    private let makeTap: MakeRoute?
    private let makeScreenCapture: MakeRoute
    private var running: (any LiveAudioSource)?
    private var starting: (any LiveAudioSource)?
    private var inStart = false
    private var cancelled = false
    private var paused = false
    private var tee: (@Sendable ([Float]) -> Void)?
    private var endHandler: (@Sendable () -> Void)?
    private var writeFailHandler: (@Sendable (String) -> Void)?

    public init(permissions: CapturePermissionCheck = .live) {
        self.init(permissions: permissions, sink: nil)
    }

    /// Hands the converted samples to `sink` instead of writing a file.
    public init(permissions: CapturePermissionCheck = .live, samples sink: @escaping @Sendable ([Float]) -> Void) {
        self.init(permissions: permissions, sink: sink)
    }

    private init(permissions: CapturePermissionCheck, sink: (@Sendable ([Float]) -> Void)?) {
        self.init(
            permissions: permissions,
            makeTap: Self.tapRoute(sink: sink),
            makeScreenCapture: { SystemAudioSource(levelMeter: $0, samples: sink) }
        )
    }

    init(permissions: CapturePermissionCheck, makeTap: MakeRoute?, makeScreenCapture: @escaping MakeRoute) {
        self.permissions = permissions
        self.makeTap = makeTap
        self.makeScreenCapture = makeScreenCapture
    }

    private static func tapRoute(sink: (@Sendable ([Float]) -> Void)?) -> MakeRoute? {
        guard #available(macOS 14.2, *) else { return nil }
        return { WholeMacTapSource(levelMeter: $0, samples: sink) }
    }

    public func start() async throws {
        guard running == nil, !inStart else { return }
        inStart = true
        defer { inStart = false }
        if makeTap != nil { _ = await permissions.tapAllowed() }
        switch SystemAudioRoute.choose(tapAvailable: makeTap != nil, permission: permissions.tapStatus()) {
        case .refuse:
            throw Self.refusal()
        case .tap:
            if try await startTap() { return }
        case .screenCapture, .fail:
            break
        }
        try await run(makeScreenCapture(levelMeter))
    }

    /// True once the tap runs or waits for something to play; false when it couldn't be built or started and the screen route is to take over.
    private func startTap() async throws -> Bool {
        guard let makeTap else { return false }
        let tap = makeTap(levelMeter)
        do {
            try await run(tap)
            return true
        } catch {
            await tap.setTee(nil)
            await tap.cancel()
            if cancelled { throw CancellationError() }
            switch SystemAudioRoute.choose(tapAvailable: true, permission: permissions.tapStatus(), tapError: error) {
            case .screenCapture:
                ParolaLog.notice(.audioCapture, "the system audio tap did not start, recording through screen capture", [.error: .error(error)])
                return false
            case .refuse:
                throw Self.refusal()
            case .tap, .fail:
                throw error
            }
        }
    }

    private func run(_ source: any LiveAudioSource) async throws {
        guard !cancelled else { throw CancellationError() }
        starting = source
        defer { starting = nil }
        await source.setTee(tee)
        if let endHandler { await source.whenCaptureEnds(endHandler) }
        if let writeFailHandler { await source.whenWriteFails(writeFailHandler) }
        try await source.start()
        guard !cancelled else {
            await source.cancel()
            throw CancellationError()
        }
        running = source
        if paused { await source.setPaused(true) }
    }

    private static func refusal() -> ParolaError {
        ParolaLog.notice(.audioCapture, "system audio not recorded, system audio recording is refused")
        return ParolaError.captureUnavailable(FixedFailureText.systemAudioRecordingNotAllowed)
    }

    public func prepare() async throws -> URL {
        guard let running else { throw ParolaError.captureUnavailable(FixedFailureText.systemAudioDidNotStart) }
        return try await running.prepare()
    }

    public func inFlightURL() async -> URL? {
        await running?.inFlightURL()
    }

    public func setPaused(_ paused: Bool) async {
        self.paused = paused
        await running?.setPaused(paused)
    }

    public func setTee(_ tee: (@Sendable ([Float]) -> Void)?) async {
        self.tee = tee
        await (running ?? starting)?.setTee(tee)
    }

    public func whenCaptureEnds(_ handler: @escaping @Sendable () -> Void) async {
        endHandler = handler
        await (running ?? starting)?.whenCaptureEnds(handler)
    }

    public func whenWriteFails(_ handler: @escaping @Sendable (String) -> Void) async {
        writeFailHandler = handler
        await (running ?? starting)?.whenWriteFails(handler)
    }

    public func cancel() async {
        cancelled = true
        await (running ?? starting)?.cancel()
    }
}
#endif
