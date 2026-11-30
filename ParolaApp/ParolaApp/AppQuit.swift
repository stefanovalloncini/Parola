import AppKit

@MainActor
enum AppQuit {
    /// Waits for a default-mode run-loop turn: from inside a main-queue block or a main-actor job, or a modal loop either runs, AppKit's wait for the quit's answer can't drain the main queue, so the quit's own work would never run.
    static func request(terminate: @escaping @MainActor @Sendable () -> Void = { NSApp.terminate(nil) }) {
        MainRunLoopTurn.perform(terminate)
    }
}

@MainActor
enum MainRunLoopTurn {
    /// Runs `body` on a later default-mode turn of the main run loop, outside any Swift task or main-queue block, so a modal loop it starts isn't nested in one.
    static func perform(_ body: @escaping @MainActor @Sendable () -> Void) {
        let loop = CFRunLoopGetMain()
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
            MainActor.assumeIsolated { body() }
        }
        CFRunLoopWakeUp(loop)
    }
}
