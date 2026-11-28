import AppKit
import Foundation

@MainActor
final class BrowserURLResolver {
    static let shared = BrowserURLResolver()

    static let supportedBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "company.thebrowser.Browser",
        "org.mozilla.firefox",
    ]

    private struct CacheEntry {
        let url: URL?
        let expires: Date
    }

    private let cacheLifetime: TimeInterval = 0.5
    private var cache: [String: CacheEntry] = [:]
    private let automationPermitted: @Sendable (String) -> Bool
    private let runScript: @Sendable (String) async -> String?
    private let isRunning: @MainActor (String) -> Bool

    init(
        automationPermitted: @escaping @Sendable (String) -> Bool = { BrowserURLResolver.automationIsPermitted($0) },
        runScript: @escaping @Sendable (String) async -> String? = { await BrowserURLResolver.runAppleScript($0) },
        isRunning: @escaping @MainActor (String) -> Bool = { BrowserURLResolver.isRunning(bundleID: $0) }
    ) {
        self.automationPermitted = automationPermitted
        self.runScript = runScript
        self.isRunning = isRunning
    }

    /// The front tab only when macOS already lets Parola script that browser: asking never raises the Automation prompt, and no script runs without it.
    func currentURLIfAllowed(for bundleID: String) async -> URL? {
        guard Self.scriptSource(for: bundleID) != nil else { return nil }
        let permitted = automationPermitted
        let allowed = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: permitted(bundleID)) }
        }
        guard allowed else { return nil }
        return await currentURL(for: bundleID)
    }

    /// Asks macOS for leave to script the browser, raising the Automation prompt once. Only for the user adding a URL rule, never on a key press.
    static func requestAutomation(for bundleID: String) async {
        guard scriptSource(for: bundleID) != nil, !TestHostSandbox.isTestHost(ProcessInfo.processInfo.environment) else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
                _ = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
                continuation.resume()
            }
        }
    }

    enum AutomationAnswer: Sendable, Equatable {
        case allowed
        case denied
        /// Not asked yet, or the browser isn't running to say.
        case unknown
    }

    /// Never asks. Denied only when the person turned Parola off for that browser in Privacy & Security › Automation.
    nonisolated static func automationAnswer(for bundleID: String) -> AutomationAnswer {
        guard scriptSource(for: bundleID) != nil, !TestHostSandbox.isTestHost(ProcessInfo.processInfo.environment) else { return .unknown }
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        switch AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false) {
        case OSStatus(noErr): return .allowed
        case OSStatus(errAEEventNotPermitted): return .denied
        default: return .unknown
        }
    }

    /// Never asks: `askUserIfNeeded` is false, so a browser Parola hasn't been allowed to script answers no.
    nonisolated static func automationIsPermitted(_ bundleID: String) -> Bool {
        guard !TestHostSandbox.isTestHost(ProcessInfo.processInfo.environment) else { return false }
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false) == noErr
    }

    func currentURL(for bundleID: String) async -> URL? {
        guard let script = Self.scriptSource(for: bundleID) else { return nil }
        if let cached = cache[bundleID], cached.expires > Date() {
            return cached.url
        }
        guard isRunning(bundleID) else {
            cache[bundleID] = CacheEntry(url: nil, expires: Date().addingTimeInterval(cacheLifetime))
            return nil
        }
        let raw = await runScript(script)
        let url = raw.flatMap { URL(string: $0) }
        cache[bundleID] = CacheEntry(url: url, expires: Date().addingTimeInterval(cacheLifetime))
        return url
    }

    func invalidate() {
        cache.removeAll(keepingCapacity: true)
    }

    private static func isRunning(bundleID: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleID }
    }

    private nonisolated static func scriptSource(for bundleID: String) -> String? {
        let body: String?
        switch bundleID {
        case "com.apple.Safari":
            body = #"tell application "Safari" to get URL of current tab of front window"#
        case "com.google.Chrome", "com.google.Chrome.canary", "com.brave.Browser", "com.microsoft.edgemac":
            let appName = chromiumAppName(for: bundleID)
            body = "tell application \"\(appName)\" to get URL of active tab of front window"
        case "company.thebrowser.Browser":
            body = #"tell application "Arc" to get URL of active tab of front window"#
        case "org.mozilla.firefox":
            body = #"tell application "Firefox" to get «class URL» of front window"#
        default:
            body = nil
        }
        // A busy browser otherwise holds the Apple Event for its ~2 minute default; the
        // lookup sits inside the dictation start/stop path, so fail fast instead.
        return body.map { "with timeout of 3 seconds\n\($0)\nend timeout" }
    }

    private nonisolated static func chromiumAppName(for bundleID: String) -> String {
        switch bundleID {
        case "com.google.Chrome": return "Google Chrome"
        case "com.google.Chrome.canary": return "Google Chrome Canary"
        case "com.brave.Browser": return "Brave Browser"
        case "com.microsoft.edgemac": return "Microsoft Edge"
        default: return "Google Chrome"
        }
    }

    // Serial queue: NSAppleScript isn't thread-safe, but confining each script to one background
    // queue is fine and keeps the cross-process Apple Events round-trip off the main thread.
    private nonisolated static let scriptQueue = DispatchQueue(label: "com.parola.browser-url", qos: .userInitiated)

    nonisolated private static func runAppleScript(_ source: String) async -> String? {
        await withCheckedContinuation { continuation in
            scriptQueue.async {
                var errorInfo: NSDictionary?
                guard let script = NSAppleScript(source: source) else {
                    continuation.resume(returning: nil)
                    return
                }
                let descriptor = script.executeAndReturnError(&errorInfo)
                if errorInfo != nil {
                    continuation.resume(returning: nil)
                    return
                }
                let trimmed = descriptor.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: (trimmed?.isEmpty ?? true) ? nil : trimmed)
            }
        }
    }
}
