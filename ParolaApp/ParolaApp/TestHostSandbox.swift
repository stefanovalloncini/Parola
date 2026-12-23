import AppKit
import Darwin
import Foundation

/// The unit-test host's own defaults suite, library and models folder, named after its process.
struct TestHostSandbox: Sendable {
    static let namePrefix = "parola-test-host-"

    let defaultsSuite: String
    let library: URL
    let models: URL

    /// Prepared once per process: preparing again would clear the suite the running host reads.
    static let current = prepare(
        pid: getpid(),
        preferences: URL.libraryDirectory.appending(path: "Preferences", directoryHint: .isDirectory),
        temporary: FileManager.default.temporaryDirectory
    )

    /// `xcodebuild test` sets it before `ParolaApp.init` runs; under Swift Testing its value is empty.
    static func isTestHost(_ environment: [String: String]) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil
    }

    static func prepare(pid: Int32, preferences: URL, temporary: URL) -> TestHostSandbox {
        sweepLeftovers(preferences: preferences, temporary: temporary)
        let name = namePrefix + String(pid)
        UserDefaults.standard.removePersistentDomain(forName: name)
        let root = temporary.appending(path: name, directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: root)
        let library = root.appending(path: "Library", directoryHint: .isDirectory)
        let models = root.appending(path: "Models", directoryHint: .isDirectory)
        for folder in [library, models] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        return TestHostSandbox(defaultsSuite: name, library: library, models: models)
    }

    /// Two hosts can run at once, so only what a finished host left behind goes.
    static func sweepLeftovers(preferences: URL, temporary: URL) {
        for (folder, suffix) in [(preferences, ".plist"), (temporary, "")] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names {
                guard let pid = leftoverPID(name, suffix: suffix), !isRunning(pid) else { continue }
                try? FileManager.default.removeItem(at: folder.appending(path: name))
            }
        }
    }

    static func isRunning(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    private static func leftoverPID(_ name: String, suffix: String) -> Int32? {
        guard name.hasPrefix(namePrefix), name.hasSuffix(suffix) else { return nil }
        return Int32(name.dropFirst(namePrefix.count).dropLast(suffix.count))
    }
}

/// A unit-test host's windows are ordered in for the tests but kept clear, click-through and out of Mission Control, so none shows.
@MainActor
enum TestHostWindows {
    static func keepClear() {
        let names: [Notification.Name] = [
            NSWindow.didChangeScreenNotification, NSWindow.didExposeNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
        ]
        for name in names {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let window = note.object as? NSWindow else { return }
                MainActor.assumeIsolated { clear(window) }
            }
        }
        let sweep = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { NSApp.windows.forEach(clear) }
        }
        RunLoop.main.add(sweep, forMode: .common)
    }

    static func clear(_ window: NSWindow) {
        if window.collectionBehavior.isEmpty { window.collectionBehavior = [.transient, .ignoresCycle] }
        guard window.screen != nil, window.alphaValue != 0 || !window.ignoresMouseEvents else { return }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
    }
}
