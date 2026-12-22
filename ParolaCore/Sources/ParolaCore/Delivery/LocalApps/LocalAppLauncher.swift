import Foundation

/// Why a hand-off to an app on this Mac did not happen.
public enum LocalAppFailure: Error, Sendable, Equatable {
    case notInstalled(app: String)
    case permissionDenied(app: String)
    case failed(app: String, reason: String)
    /// The app was asked for the note and didn't answer in time, so it may still make it and a retry could make a second.
    case unanswered(app: String)
}

/// How a destination reaches an app on this Mac. The app supplies the real one; ParolaCore only builds what is handed over.
public protocol LocalAppLauncher: Sendable {
    /// Opens a URL in the app that answers its scheme, without bringing the app forward.
    func open(_ url: URL, app: String) async throws
    /// Runs an AppleScript that talks to `app`.
    func runScript(_ source: String, app: String) async throws
}

/// The launcher a build without a desktop has: every app is missing.
public struct UnavailableLocalApps: LocalAppLauncher {
    public init() {}

    public func open(_ url: URL, app: String) async throws {
        throw LocalAppFailure.notInstalled(app: app)
    }

    public func runScript(_ source: String, app: String) async throws {
        throw LocalAppFailure.notInstalled(app: app)
    }
}
