import Foundation

/// Single source of truth for Parola's outbound links. Centralized so making the repo public is a one-line change.
enum SupportLinks {
    static let repository = URL(string: "https://github.com/stefanovalloncini/Parola")!
    static let releases = repository.appending(path: "releases")
    static let site = URL(string: "https://parola.stefanovalloncini.com/")!
    static var website: URL { sitePage("") }
    static var privacy: URL { sitePage("privacy/") }
    static let feedbackEmail = "feedback@example.com"

    static var feedbackMailto: URL? {
        URL(string: "mailto:\(feedbackEmail)?subject=Parola%20feedback")
    }

    /// The site has English and Italian pages; this picks the one in the language the app runs in.
    private static func sitePage(_ path: String) -> URL {
        let italian = Bundle.main.preferredLocalizations.first?.hasPrefix("it") == true
        return site.appending(path: (italian ? "it/" : "") + path)
    }
}
