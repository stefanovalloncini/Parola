import AppKit

@MainActor
enum AppQuit {
    /// Waits for a default-mode run-loop turn: from inside a main-queue block or a main-actor job, or a modal loop either runs, AppKit's wait for the quit's answer can't drain the main queue, so the quit's own work would never run.
    static func request(terminate: @escaping @MainActor @Sendable () -> Void = { NSApp.terminate(nil) }) {
        let loop = CFRunLoopGetMain()
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
            MainActor.assumeIsolated { terminate() }
        }
        CFRunLoopWakeUp(loop)
    }
}
