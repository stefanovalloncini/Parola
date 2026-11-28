import AppKit
import Foundation

/// Tells the model when the Mac goes to sleep and when it wakes, and for how long it slept, and when the screen locks or another user takes the Mac.
@MainActor
final class SystemSleepObserver {
    nonisolated static let screenLocked = Notification.Name("com.apple.screenIsLocked")

    private var tokens: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var sleptAt: Date?

    func bind(
        _ model: AppModel,
        to center: NotificationCenter = NSWorkspace.shared.notificationCenter,
        locks lockCenter: NotificationCenter = DistributedNotificationCenter.default()
    ) {
        guard tokens.isEmpty else { return }
        let workspace = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self, weak model] _ in
                MainActor.assumeIsolated {
                    let now = Date()
                    self?.sleptAt = now
                    model?.systemWillSleep(at: now)
                }
            },
            center.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak model] _ in
                MainActor.assumeIsolated { model?.endDictationTakeWithoutTyping() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self, weak model] _ in
                MainActor.assumeIsolated {
                    let length = self?.sleptAt.map { Date().timeIntervalSince($0) } ?? 0
                    self?.sleptAt = nil
                    Task { await model?.systemDidWake(asleepFor: length) }
                }
            },
        ]
        let lock = lockCenter.addObserver(forName: Self.screenLocked, object: nil, queue: .main) { [weak model] _ in
            MainActor.assumeIsolated { model?.endDictationTakeWithoutTyping() }
        }
        tokens = workspace.map { (center, $0) } + [(lockCenter, lock)]
    }

    isolated deinit {
        for (center, token) in tokens { center.removeObserver(token) }
    }
}
