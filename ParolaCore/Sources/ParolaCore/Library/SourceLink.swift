import Foundation

/// The address a link transcription came from, and the comparison that tells two spellings of one video apart from two videos.
public enum SourceLink {
    /// The address when it is a web one; a file URL or nothing gives nil.
    public static func webAddress(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host() != nil
        else { return nil }
        return url.absoluteString
    }

    private static let youTubeHosts: Set<String> = ["youtube.com", "m.youtube.com", "music.youtube.com", "youtube-nocookie.com"]
    private static let youTubePathPrefixes = ["shorts", "embed", "live", "v"]
    private static let trackingParameters: Set<String> = ["fbclid"]
    private static let youTubeTrackingParameters: Set<String> = ["si", "feature", "pp"]

    /// Equal for every spelling of one page: host case, `www.`, http against https, a trailing slash, tracking parameters, and the YouTube watch, share and shorts forms.
    public static func key(for url: URL) -> String? {
        guard let host = url.host()?.lowercased(), webAddress(of: url) != nil else { return nil }
        let bareHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = components?.percentEncodedPath ?? url.path
        let segments = path.split(separator: "/").map(String.init)

        if bareHost == "youtu.be", let id = segments.first { return "youtube:\(id)" }
        let onYouTube = youTubeHosts.contains(bareHost)
        if onYouTube {
            if segments.first == "watch",
               let id = components?.queryItems?.first(where: { $0.name == "v" })?.value, !id.isEmpty {
                return "youtube:\(id)"
            }
            if segments.count >= 2, youTubePathPrefixes.contains(segments[0]) { return "youtube:\(segments[1])" }
        }

        let query = (components?.queryItems ?? [])
            .filter { item in
                let name = item.name.lowercased()
                return !name.hasPrefix("utm_") && !trackingParameters.contains(name)
                    && !(onYouTube && youTubeTrackingParameters.contains(name))
            }
            .map { "\($0.name)=\($0.value ?? "")" }
            .sorted()
            .joined(separator: "&")
        let tail = segments.isEmpty ? "" : "/" + segments.joined(separator: "/")
        let route = components?.fragment.flatMap { $0.hasPrefix("/") || $0.hasPrefix("!") ? "#\($0)" : nil } ?? ""
        return "\(bareHost)\(tail)\(query.isEmpty ? "" : "?\(query)")\(route)"
    }

    /// The live entries made from this link, newest first; entries with no link kept never match.
    public static func entries(matching link: URL, in entries: [LibraryEntry]) -> [LibraryEntry] {
        guard let wanted = key(for: link) else { return [] }
        return entries
            .filter { entry in
                guard entry.deletedAt == nil, let stored = entry.sourceLink, let url = URL(string: stored) else { return false }
                return key(for: url) == wanted
            }
            .sorted { $0.createdAt > $1.createdAt }
    }
}
