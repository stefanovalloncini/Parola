import AppKit
import Foundation
import ParolaDictation

/// A mouse button other than the left and right ones, by `NSEvent.buttonNumber`, used as the dictation key.
enum DictationMouseButton {
    static let none = 0

    static func isUsable(_ buttonNumber: Int) -> Bool { buttonNumber >= 2 }

    static func displayName(_ buttonNumber: Int, bundle: Bundle = .main) -> String {
        String(localized: "Mouse Button \(buttonNumber + 1)", bundle: bundle)
    }
}

/// Turns the chosen button's downs and ups into presses and releases: other buttons, a second down and an up without a down send nothing.
struct MouseButtonPress {
    let button: Int
    private(set) var isDown = false

    init(button: Int) {
        self.button = button
    }

    mutating func apply(type: NSEvent.EventType, buttonNumber: Int) -> HotkeyEvent? {
        guard DictationMouseButton.isUsable(button), buttonNumber == button else { return nil }
        switch type {
        case .otherMouseDown where !isDown:
            isDown = true
            return .press
        case .otherMouseUp where isDown:
            isDown = false
            return .release
        default:
            return nil
        }
    }
}

@MainActor
final class MouseButtonMonitor: HotkeyMonitor {
    private static let mask: NSEvent.EventTypeMask = [.otherMouseDown, .otherMouseUp]
    private let registry: CarbonHotkeyRegistry
    private var press: MouseButtonPress
    private var tokens: [Any] = []
    private var handler: (@Sendable (HotkeyEvent) -> Void)?

    init(button: Int, registry: CarbonHotkeyRegistry = .shared) {
        self.press = MouseButtonPress(button: button)
        self.registry = registry
    }

    isolated deinit {
        uninstall()
    }

    nonisolated func start(handler: @escaping @Sendable (HotkeyEvent) -> Void) async {
        await MainActor.run { self.install(handler: handler) }
    }

    nonisolated func stop() async {
        await MainActor.run { self.uninstall() }
    }

    private func install(handler: @escaping @Sendable (HotkeyEvent) -> Void) {
        uninstall()
        self.handler = handler
        press = MouseButtonPress(button: press.button)
        if let global = NSEvent.addGlobalMonitorForEvents(matching: Self.mask, handler: { [weak self] event in
            let type = event.type, number = event.buttonNumber
            MainActor.assumeIsolated { self?.receive(type: type, buttonNumber: number) }
        }) {
            tokens.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: Self.mask, handler: { [weak self] event in
            let type = event.type, number = event.buttonNumber
            MainActor.assumeIsolated { self?.receive(type: type, buttonNumber: number) }
            return event
        }) {
            tokens.append(local)
        }
    }

    func receive(type: NSEvent.EventType, buttonNumber: Int) {
        if type == .otherMouseDown, !press.isDown, registry.isSuspended { return }
        guard let event = press.apply(type: type, buttonNumber: buttonNumber) else { return }
        handler?(event)
    }

    private func uninstall() {
        for token in tokens { NSEvent.removeMonitor(token) }
        tokens = []
        press = MouseButtonPress(button: press.button)
        handler = nil
    }
}

/// Sends the events of several monitors to one handler, so a key and a mouse button both start dictation.
final class CombinedHotkeyMonitor: HotkeyMonitor {
    let monitors: [any HotkeyMonitor]

    init(_ monitors: [any HotkeyMonitor]) {
        self.monitors = monitors
    }

    func start(handler: @escaping @Sendable (HotkeyEvent) -> Void) async {
        for monitor in monitors { await monitor.start(handler: handler) }
    }

    func startTimed(_ handler: @escaping @Sendable (HotkeyEvent, Date) -> Void) async {
        for monitor in monitors { await monitor.startTimed(handler) }
    }

    func stop() async {
        for monitor in monitors { await monitor.stop() }
    }
}
