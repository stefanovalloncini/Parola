#if os(macOS)
import Foundation

/// Fetches what a link points at: its audio for transcribing, the captions it already has, or a playlist's list of videos.
public protocol LinkFetcher: Sendable {
    func fetchAudio(url: URL, progress: @escaping @Sendable (LinkFetchEvent) -> Void) async throws -> FetchedMedia
    func fetchCaptions(url: URL, language: String?) async throws -> FetchedCaptions
    /// The playlist's videos in its order; downloads nothing.
    func listPlaylist(url: URL) async throws -> LinkPlaylist
}

public extension LinkFetcher {
    func listPlaylist(url: URL) async throws -> LinkPlaylist {
        throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .unsupportedLink, site: LinkDownloadFailure.site(for: url)))
    }
}

/// Fetches through yt-dlp: the user's own copy if it runs, else Parola's.
public struct YtDlpLinkFetcher: LinkFetcher {
    private let features: FeatureSet
    private let locator: YtDlpLocator

    public init(features: FeatureSet = .resolve(), locator: YtDlpLocator = .standard) {
        self.features = features
        self.locator = locator
    }

    public func fetchAudio(url: URL, progress: @escaping @Sendable (LinkFetchEvent) -> Void) async throws -> FetchedMedia {
        try await YouTubeAudioSource(url: url, features: features, locator: locator).fetch(progress: progress)
    }

    public func fetchCaptions(url: URL, language: String?) async throws -> FetchedCaptions {
        try features.require(.youtube)
        return try await YouTubeSubsFetcher.fetchWithTitle(url: url, preferLanguage: language, locator: locator)
    }

    public func listPlaylist(url: URL) async throws -> LinkPlaylist {
        try features.require(.youtube)
        return try await LinkPlaylist.list(url: url, tool: await locator.locateWorking())
    }
}

/// The fetcher behind every link: a link straight to an audio or video file is downloaded with URLSession, anything else by yt-dlp.
public struct WebLinkFetcher: LinkFetcher {
    private let features: FeatureSet
    private let ytDlp: YtDlpLinkFetcher
    private let direct: DirectMediaFetcher

    public init(features: FeatureSet = .resolve(), locator: YtDlpLocator = .standard) {
        self.features = features
        ytDlp = YtDlpLinkFetcher(features: features, locator: locator)
        direct = DirectMediaFetcher(ffmpegPath: FFmpegTool.locate(searchPath: locator.childSearchPath))
    }

    public func fetchAudio(url: URL, progress: @escaping @Sendable (LinkFetchEvent) -> Void) async throws -> FetchedMedia {
        try features.require(.youtube)
        let awake = KeepAwake.system.hold("Downloading a link")
        defer { awake.end() }
        if url.isDirectMediaLink { return try await direct.fetchAudio(url: url, progress: progress) }
        return try await ytDlp.fetchAudio(url: url, progress: progress)
    }

    public func fetchCaptions(url: URL, language: String?) async throws -> FetchedCaptions {
        try features.require(.youtube)
        if url.isDirectMediaLink {
            throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .noCaptions, site: LinkDownloadFailure.site(for: url)))
        }
        return try await ytDlp.fetchCaptions(url: url, language: language)
    }

    public func listPlaylist(url: URL) async throws -> LinkPlaylist {
        try await ytDlp.listPlaylist(url: url)
    }
}

/// Answers every link with a local file it doesn't own, or with one failure; for tests and the bridge.
public struct FixtureLinkFetcher: LinkFetcher {
    private let outcome: Result<URL, ParolaError>

    public init(fixtureURL: URL) {
        outcome = .success(fixtureURL)
    }

    public init(failure: LinkDownloadFailure) {
        outcome = .failure(.linkDownloadFailed(failure))
    }

    public func fetchAudio(url: URL, progress: @escaping @Sendable (LinkFetchEvent) -> Void) async throws -> FetchedMedia {
        FetchedMedia(fileURL: try outcome.get())
    }

    public func fetchCaptions(url: URL, language: String?) async throws -> FetchedCaptions {
        _ = try outcome.get()
        throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .noCaptions, site: LinkDownloadFailure.site(for: url)))
    }
}
#endif
