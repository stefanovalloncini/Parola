import Foundation
import os

func temporaryDefaults() -> UserDefaults {
    let name = TemporarySuites.register()
    return UserDefaults(suiteName: name)!
}

enum TemporarySuites {
    private static let registered = OSAllocatedUnfairLock<[String]>(initialState: [])
    private static let prefix = "parola-test-"
    private static let staleAfter: TimeInterval = 600

    private static let setUp: Void = {
        removeStalePlists()
        atexit { TemporarySuites.discardAll() }
    }()

    static func register() -> String {
        _ = setUp
        let name = prefix + UUID().uuidString
        registered.withLock { $0.append(name) }
        return name
    }

    static func discardAll() {
        let names = registered.withLock { current -> [String] in
            defer { current.removeAll() }
            return current
        }
        names.forEach(discard)
    }

    static func discard(_ name: String) {
        UserDefaults.standard.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: plistURL(name))
    }

    static func plistURL(_ name: String) -> URL {
        preferencesDirectory.appending(path: "\(name).plist")
    }

    private static var preferencesDirectory: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appending(path: "Preferences")
    }

    private static func removeStalePlists() {
        let files = FileManager.default
        let urls = (try? files.contentsOfDirectory(
            at: preferencesDirectory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        let cutoff = Date(timeIntervalSinceNow: -staleAfter)
        for url in urls where url.lastPathComponent.hasPrefix(prefix) && url.pathExtension == "plist" {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let modified, modified < cutoff else { continue }
            UserDefaults.standard.removePersistentDomain(forName: url.deletingPathExtension().lastPathComponent)
            try? files.removeItem(at: url)
        }
    }
}
