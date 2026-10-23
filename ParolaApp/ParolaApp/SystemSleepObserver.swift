import AppKit
import Foundation

/// Tells the model when the Mac goes to sleep and when it wakes, and for how long it slept.
@MainActor
final class SystemSleepObserver {
    private var tokens: [any NSObjectProtocol] = []
    private var sleptAt: Date?

    func bind(_ model: AppModel, to center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        guard tokens.isEmpty else { return }
        tokens = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self, weak model] _ in
                MainActor.assumeIsolated {
                    let now = Date()
                    self?.sleptAt = now
                    model?.systemWillSleep(at: now)
                }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self, weak model] _ in
                MainActor.assumeIsolated {
                    let length = self?.sleptAt.map { Date().timeIntervalSince($0) } ?? 0
                    self?.sleptAt = nil
                    Task { await model?.systemDidWake(asleepFor: length) }
                }
            },
        ]
    }

    isolated deinit {
        for token in tokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }
}
