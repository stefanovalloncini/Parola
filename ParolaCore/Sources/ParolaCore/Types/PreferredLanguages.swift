import Foundation
import os

/// The person's languages as the app sees them. A helper process is told the app's, since macOS gives the languages
/// picked for Parola alone only to the app itself.
enum PreferredLanguages {
    private static let told = OSAllocatedUnfairLock<(preferred: [String], locale: Locale)?>(initialState: nil)

    static var preferred: [String] {
        told.withLock { $0?.preferred } ?? Locale.preferredLanguages
    }

    static var locale: Locale {
        told.withLock { $0?.locale } ?? Locale.current
    }

    static func use(preferred: [String], locale: String) {
        told.withLock { $0 = (preferred, Locale(identifier: locale)) }
    }
}
