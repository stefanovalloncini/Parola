import Foundation

/// Which build of the app this process belongs to. Parola Dev says so in its Info.plist (`ParolaVariant`), and the
/// folders, keychain services and URL scheme follow from it, so Dev never reads or writes what Parola keeps.
/// A process without the key, such as the CLI, a test or the Quick Look extension, is Parola.
public enum AppVariant: String, Sendable {
    case standard
    case dev

    public static let current = AppVariant(infoValue: Bundle.main.object(forInfoDictionaryKey: "ParolaVariant") as? String)

    public init(infoValue: String?) {
        self = infoValue.flatMap(AppVariant.init(rawValue:)) ?? .standard
    }

    /// The app's name, and its folder's name under Application Support and Caches.
    public var name: String {
        switch self {
        case .standard: "Parola"
        case .dev: "Parola Dev"
        }
    }

    public var urlScheme: String {
        switch self {
        case .standard: "parola"
        case .dev: "parola-dev"
        }
    }

    public var applicationSupport: URL {
        URL.applicationSupportDirectory.appending(path: name, directoryHint: .isDirectory)
    }

    public func keychainService(_ service: String) -> String {
        switch self {
        case .standard: service
        case .dev: service + ".dev"
        }
    }
}
