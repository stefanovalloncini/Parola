import AppKit
import Foundation
import ParolaCore

/// Reaches Bear through its URL scheme and Apple Notes through Apple Events.
struct SystemLocalApps: LocalAppLauncher {
    private static let permissionDeniedCode = -1743

    @MainActor
    func open(_ url: URL, app: String) async throws {
        guard NSWorkspace.shared.urlForApplication(toOpen: url) != nil else {
            throw LocalAppFailure.notInstalled(app: app)
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        do {
            _ = try await NSWorkspace.shared.open(url, configuration: configuration)
        } catch {
            ParolaLog.error(.export, "an app on this Mac did not open a note's link", [.error: .error(error)])
            throw LocalAppFailure.failed(app: app, reason: FailureText.known(error) ?? "")
        }
    }

    func runScript(_ source: String, app: String) async throws {
        let failure: LocalAppFailure? = await withCheckedContinuation { continuation in
            Self.scriptQueue.async {
                var info: NSDictionary?
                guard let script = NSAppleScript(source: source) else {
                    continuation.resume(returning: .failed(app: app, reason: ""))
                    return
                }
                _ = script.executeAndReturnError(&info)
                guard let info else {
                    continuation.resume(returning: nil)
                    return
                }
                let code = (info["NSAppleScriptErrorNumber"] as? Int) ?? 0
                ParolaLog.error(.export, "a script for an app on this Mac failed", [.error: .error(NSError(domain: "NSAppleScript", code: code))])
                let failure: LocalAppFailure = switch code {
                case Self.permissionDeniedCode: .permissionDenied(app: app)
                case AppleNotesNote.unansweredErrorNumber: .unanswered(app: app)
                default: .failed(app: app, reason: "")
                }
                continuation.resume(returning: failure)
            }
        }
        if let failure { throw failure }
    }

    // NSAppleScript is not thread-safe; every script runs on this one queue, off the main thread.
    private static let scriptQueue = DispatchQueue(label: "app.parola.local-app-script", qos: .userInitiated)
}
