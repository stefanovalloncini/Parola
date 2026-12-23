import Foundation
import ParolaCore

/// Drives the first-run introduction: whether it's on screen, which half of it, and the flag that remembers it finished.
@MainActor
@Observable
final class IntroductionController {
    static let completionKey = SettingKey.introductionComplete.rawValue
    private static let welcomeKey = "hasSeenWelcome"

    /// A launch that must never show the introduction on its own — a unit-test process, or a test-mode instance that didn't ask for it — until an explicit `restart()`.
    private(set) var isSuppressed: Bool

    private(set) var isComplete: Bool
    private(set) var step: IntroductionStep

    /// Set for this launch only, when something else (an opened URL) needs the main window.
    private(set) var isDeferred = false

    /// The introduction's counterpart after an update; a launch shows one or the other.
    @ObservationIgnored let whatsNew: WhatsNewController

    @ObservationIgnored private let defaults: UserDefaults

    init(
        defaults: UserDefaults,
        mode: AppBootstrap.Mode,
        showsInTestMode: Bool,
        version: String = Parola.version,
        features: FeatureSet = .all,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.defaults = defaults
        self.isSuppressed = environment["XCTestConfigurationFilePath"] != nil
            || (mode == .test && !showsInTestMode)

        if defaults.object(forKey: Self.completionKey) == nil, defaults.bool(forKey: Self.welcomeKey) {
            self.isComplete = true
            defaults.set(true, for: .introductionComplete)
            // Retiring the old key is what lets Reset ▸ all bring the introduction back for an upgrader.
            defaults.removeObject(forKey: Self.welcomeKey)
        } else {
            self.isComplete = defaults.bool(.introductionComplete)
        }

        var opening = IntroductionStep.hello
        #if DEBUG
        if let name = environment["PAROLA_INTRODUCTION_STEP"], let wanted = IntroductionStep(rawValue: name) {
            opening = wanted
        }
        #endif
        self.step = opening
        self.whatsNew = WhatsNewController(
            defaults: defaults, version: version, features: features,
            usedBefore: defaults.bool(.introductionComplete), suppressed: mode == .test || environment["XCTestConfigurationFilePath"] != nil
        )
    }

    var isPresented: Bool { !isComplete && !isDeferred && !isSuppressed }

    func advance() {
        step = .transcribe
    }

    func finish() {
        setComplete(true)
        step = .hello
    }

    func restart() {
        setComplete(false)
        isDeferred = false
        isSuppressed = false
        step = .hello
    }

    func `defer`() {
        guard !isDeferred else { return }
        isDeferred = true
    }

    /// Follows a Reset or an Import that rewrote the flag underneath us. Reads, never writes.
    func reloadFromDefaults() {
        // A reload landing mid-introduction would pull the scene out from under the user.
        guard !isPresented else { return }
        isComplete = defaults.bool(.introductionComplete)
    }

    private func setComplete(_ value: Bool) {
        isComplete = value
        defaults.set(value, for: .introductionComplete)
    }
}
