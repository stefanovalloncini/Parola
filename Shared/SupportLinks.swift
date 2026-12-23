import Foundation

/// Single source of truth for Parola's outbound links.
enum SupportLinks {
    static let repository = URL(string: "https://github.com/stefanovalloncini/Parola")!
    static let releases = repository.appending(path: "releases")
    static let changelog = repository.appending(path: "blob/main/CHANGELOG.md")
    static let feedback = repository.appending(path: "issues/new")
    static func guide(_ name: String) -> URL { repository.appending(path: "blob/main/docs/\(name).md") }
    static let site = URL(string: "https://parola.stefanovalloncini.com/")!
    static var website: URL { sitePage("") }
    static var privacy: URL { sitePage("privacy/") }

    /// The site has English and Italian pages; this picks the one in the language the app runs in.
    private static func sitePage(_ path: String) -> URL {
        let italian = Bundle.main.preferredLocalizations.first?.hasPrefix("it") == true
        return site.appending(path: (italian ? "it/" : "") + path)
    }
}
