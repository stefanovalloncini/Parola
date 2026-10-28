import AppKit

/// Brings an app forward and waits for the system to say it is in front, rather than polling.
@MainActor
final class AppActivationWaiter {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var observer: NSObjectProtocol?

    func bringForward(_ app: NSRunningApplication, timeout: Duration) async -> Bool {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { return true }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] note in
                let activated = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated {
                    if activated == app.processIdentifier { self?.finish(true) }
                }
            }
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.finish(false)
            }
            app.activate()
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { finish(true) }
        }
    }

    private func finish(_ result: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        continuation.resume(returning: result)
    }
}
