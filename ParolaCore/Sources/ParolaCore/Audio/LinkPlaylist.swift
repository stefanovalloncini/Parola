import Foundation

/// A playlist's videos, listed without downloading any of them.
public struct LinkPlaylist: Equatable, Sendable {
    public struct Video: Equatable, Sendable {
        public var url: URL
        public var title: String?

        public init(url: URL, title: String? = nil) {
            self.url = url
            self.title = title
        }
    }

    public var title: String?
    public var videos: [Video]

    public init(title: String? = nil, videos: [Video]) {
        self.title = title
        self.videos = videos
    }
}

public extension URL {
    /// True for a YouTube playlist's own page. A video opened from a playlist is that video.
    var isYouTubePlaylist: Bool {
        guard isOnYouTube, path == "/playlist" || path == "/playlist/" else { return false }
        return URLComponents(url: self, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "list" && $0.value?.isEmpty == false } == true
    }

    /// True for a YouTube channel's page or one of its tabs, which stands for every video it has. `/@name/live` is the video it streams now.
    var isYouTubeChannel: Bool {
        guard isOnYouTube else { return false }
        let parts = path.split(separator: "/")
        guard let first = parts.first, first.hasPrefix("@") || ["channel", "c", "user"].contains(first) else { return false }
        return parts.last != "live" || parts.count != (first.hasPrefix("@") ? 2 : 3)
    }

    private var isOnYouTube: Bool {
        guard let host = host?.lowercased() else { return false }
        return ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"].contains(host)
    }
}

#if os(macOS)
extension LinkPlaylist {
    /// Lists the playlist with yt-dlp, which reads its pages and downloads nothing.
    static func list(url: URL, tool: YtDlpTool?, clock: any Clock<Duration> = ContinuousClock()) async throws -> LinkPlaylist {
        let site = LinkDownloadFailure.site(for: url)
        guard let tool else { throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .toolMissing, site: site)) }
        let output = try await YouTubeProcess.fetch(
            tool: tool, arguments: arguments(url: url), run: .playlist, watch: .wallClock(seconds: 120), site: site, clock: clock
        )
        try Task.checkCancellation()
        let listed = output.lines.compactMap { line in if case .item(let item) = line { item } else { nil } }
        // One unavailable video makes yt-dlp exit with an error after it has listed the others.
        guard !listed.isEmpty else {
            guard output.status != 0 else { throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .unsupportedLink, site: site)) }
            let failure = await YouTubeProcess.failure(
                exitStatus: output.status, stderr: output.stderr, stdout: output.stdoutText, tool: tool, site: site, clock: clock
            )
            throw ParolaError.linkDownloadFailed(failure)
        }
        var seen = Set<String>()
        let videos = listed.filter { $0.isAvailable && seen.insert(SourceLink.key(for: $0.video.url) ?? $0.video.url.absoluteString).inserted }
        return LinkPlaylist(title: listed.lazy.compactMap(\.playlistTitle).first, videos: videos.map(\.video))
    }

    static func arguments(url: URL) -> [String] {
        ["--flat-playlist", "--socket-timeout", "30", "--print", YtDlpLine.itemTemplate, url.absoluteString]
    }

    /// One line of the listing.
    struct Item: Equatable, Sendable {
        var video: Video
        var playlistTitle: String?

        /// YouTube lists a private or deleted video under one of these names.
        var isAvailable: Bool { video.title != "[Private video]" && video.title != "[Deleted video]" }

        init?(json: String) {
            let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
            guard let object, let url = (object["url"] as? String).flatMap(URL.init(string:)), url.isWebLink else { return nil }
            video = Video(url: url, title: object["title"] as? String)
            playlistTitle = object["playlist_title"] as? String
        }
    }
}
#endif
