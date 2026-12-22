import AppKit
import Carbon.HIToolbox
import Foundation
import ParolaCore
import ParolaDictation

@MainActor
protocol LoneModifierEventSource: AnyObject {
    func install(key: LoneModifierKey, handler: @escaping @MainActor (LoneModifierPress.Input) -> Void) -> [Any]
    func install(key: LoneModifierKey, allowsShift: Bool, handler: @escaping @MainActor (LoneModifierPress.Input) -> Void) -> [Any]
    func remove(_ tokens: [Any])
}

extension LoneModifierEventSource {
    func install(key: LoneModifierKey, allowsShift: Bool, handler: @escaping @MainActor (LoneModifierPress.Input) -> Void) -> [Any] {
        install(key: key, handler: handler)
    }
}

@MainActor
final class NSEventLoneModifierSource: LoneModifierEventSource {
    private static let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .systemDefined, .leftMouseDown, .rightMouseDown, .otherMouseDown]

    func install(key: LoneModifierKey, handler: @escaping @MainActor (LoneModifierPress.Input) -> Void) -> [Any] {
        install(key: key, allowsShift: false, handler: handler)
    }

    func install(key: LoneModifierKey, allowsShift: Bool, handler: @escaping @MainActor (LoneModifierPress.Input) -> Void) -> [Any] {
        var tokens: [Any] = []
        if let global = NSEvent.addGlobalMonitorForEvents(matching: Self.mask, handler: { event in
            guard let input = Self.read(event, for: key, allowsShift: allowsShift) else { return }
            MainActor.assumeIsolated { handler(input) }
        }) {
            tokens.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: Self.mask, handler: { event in
            if let input = Self.read(event, for: key, allowsShift: allowsShift) {
                MainActor.assumeIsolated {
                    if !Self.opensDictationMenu(event) { handler(input) }
                }
            }
            return event
        }) {
            tokens.append(local)
        }
        return tokens
    }

    /// The click that opens the HUD's menu is not other input: it must not cancel a hold that just started.
    static func opensDictationMenu(_ event: NSEvent) -> Bool {
        guard let panel = event.window as? FloatingPanel, panel.onSecondaryClick != nil else { return false }
        return FloatingPanel.isSecondaryClick(event)
    }

    func remove(_ tokens: [Any]) {
        for token in tokens { NSEvent.removeMonitor(token) }
    }

    nonisolated static func read(_ event: NSEvent, for key: LoneModifierKey, allowsShift: Bool) -> LoneModifierPress.Input? {
        let type = event.type
        if type == .systemDefined { return isMediaKeyDown(event) ? .otherInput : nil }
        if type == .keyDown, SyntheticKeyEvent.isOwn(event.cgEvent) { return nil }
        let carriesKeyCode = type == .keyDown || type == .flagsChanged
        return key.input(type: type, keyCode: carriesKeyCode ? event.keyCode : 0, rawFlags: event.modifierFlags.rawValue, allowsShift: allowsShift)
    }
}

private extension NSEventLoneModifierSource {
    /// A brightness, volume or playback key going down: subtype 8 with key state 0x0A, as IOKit's ev_keymap.h packs it. Every click sends other system events.
    nonisolated static func isMediaKeyDown(_ event: NSEvent) -> Bool {
        event.subtype.rawValue == 8 && (event.data1 >> 8) & 0xFF == 0x0A
    }
}

/// Why a press of the dictation key reached Parola but couldn't start a take.
enum DictationKeyRefusal: Equatable, Sendable {
    /// Accessibility is off for Parola, or on for another build of it.
    case accessibility
    /// An app holds secure input, as a password field or Terminal's Secure Keyboard Entry do; `app` is its name when macOS says.
    case secureInput(app: String?)

    enum Kind: Hashable, Sendable {
        case accessibility
        case secureInput
    }

    var kind: Kind {
        switch self {
        case .accessibility: .accessibility
        case .secureInput: .secureInput
        }
    }
}

/// The app holding secure input: macOS names its process in the session dictionary.
enum SecureInputOwner {
    @MainActor static func current() -> String? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let pid = (session["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value, pid > 0 else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.localizedName
    }
}

/// Hears one modifier key held on its own and sends dictation presses and releases for it. The press rule is in ``LoneModifierPress``.
@MainActor
final class LoneModifierMonitor: HotkeyMonitor {
    private let key: LoneModifierKey
    private let mode: DictationMode
    private let allowsShift: Bool
    private let registry: CarbonHotkeyRegistry
    private let source: any LoneModifierEventSource
    private let secureInputIsOn: @MainActor () -> Bool
    private let accessibilityGranted: @MainActor () -> Bool
    private let secureInputApp: @MainActor () -> String?
    private let refused: @MainActor (DictationKeyRefusal) -> Void
    private let keyIsDown: @Sendable (Int) -> Bool
    private let armSleep: @Sendable (Duration) async -> Void
    private var press: LoneModifierPress
    private var tokens: [Any] = []
    private var handler: (@Sendable (HotkeyEvent, Date) -> Void)?
    private var armTimer: Task<Void, Never>?
    private var heldWatch: Task<Void, Never>?

    init(
        key: LoneModifierKey,
        mode: DictationMode,
        allowsShift: Bool = false,
        registry: CarbonHotkeyRegistry = .shared,
        source: any LoneModifierEventSource = NSEventLoneModifierSource(),
        secureInputIsOn: @escaping @MainActor () -> Bool = { IsSecureEventInputEnabled() },
        accessibilityGranted: @escaping @MainActor () -> Bool = { AXIsProcessTrusted() },
        secureInputApp: @escaping @MainActor () -> String? = { SecureInputOwner.current() },
        refused: @escaping @MainActor (DictationKeyRefusal) -> Void = { _ in },
        keyIsDown: @escaping @Sendable (Int) -> Bool = {
            CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0))
        },
        armSleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.key = key
        self.mode = mode
        self.allowsShift = allowsShift
        self.registry = registry
        self.source = source
        self.secureInputIsOn = secureInputIsOn
        self.accessibilityGranted = accessibilityGranted
        self.secureInputApp = secureInputApp
        self.refused = refused
        self.keyIsDown = keyIsDown
        self.armSleep = armSleep
        self.press = LoneModifierPress(mode: mode)
    }

    isolated deinit {
        uninstall()
    }

    nonisolated func start(handler: @escaping @Sendable (HotkeyEvent) -> Void) async {
        await startTimed { event, _ in handler(event) }
    }

    nonisolated func startTimed(_ handler: @escaping @Sendable (HotkeyEvent, Date) -> Void) async {
        await MainActor.run { self.install(handler: handler) }
    }

    nonisolated func stop() async {
        await MainActor.run { self.uninstall() }
    }

    private func install(handler: @escaping @Sendable (HotkeyEvent, Date) -> Void) {
        uninstall()
        self.handler = handler
        press = LoneModifierPress(mode: mode)
        tokens = source.install(key: key, allowsShift: allowsShift) { [weak self] input in
            self?.receive(input, at: Date())
        }
    }

    private func uninstall() {
        source.remove(tokens)
        tokens = []
        armTimer?.cancel()
        armTimer = nil
        heldWatch?.cancel()
        heldWatch = nil
        handler = nil
    }

    private func receive(_ input: LoneModifierPress.Input, at time: Date) {
        let outputs = press.apply(input, at: time, pressAllowed: { allowsPress() })
        for output in outputs {
            switch output {
            case .startTimer:
                startArmTimer()
            case .stopTimer:
                armTimer?.cancel()
                armTimer = nil
            case .send(let event, let at):
                handler?(event, at)
            }
        }
        if press.isIdle {
            heldWatch?.cancel()
            heldWatch = nil
        } else if heldWatch == nil {
            watchHeldKey()
        }
    }

    private func allowsPress() -> Bool {
        guard !registry.isSuspended else { return false }
        if secureInputIsOn() {
            ParolaLog.notice(.dictation, "lone key press ignored: secure input is on")
            refused(.secureInput(app: secureInputApp()))
            return false
        }
        // Without Accessibility other apps' key-downs may never reach the monitor, so a shortcut would pass for a lone press.
        guard accessibilityGranted() else {
            ParolaLog.notice(.dictation, "lone key press ignored: Accessibility not granted")
            refused(.accessibility)
            return false
        }
        return true
    }

    private func startArmTimer() {
        armTimer?.cancel()
        let sleep = armSleep
        armTimer = Task { [weak self] in
            await sleep(.seconds(LoneModifierPress.armDelay))
            guard !Task.isCancelled else { return }
            self?.receive(.timerFired, at: Date())
        }
    }

    /// A key-up lost to a screen lock or a Space switch would leave push to talk listening; a poll while the key is held backs it up.
    private func watchHeldKey() {
        let code = key.rawValue
        let keyIsDown = keyIsDown
        heldWatch = Task { [weak self] in
            var missed = 0
            var seenDown = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                if Task.isCancelled { return }
                if keyIsDown(code) {
                    seenDown = true
                    missed = 0
                } else if seenDown {
                    missed += 1
                }
                if missed >= 2 {
                    self?.receive(.keyUp, at: Date())
                    return
                }
            }
        }
    }
}
