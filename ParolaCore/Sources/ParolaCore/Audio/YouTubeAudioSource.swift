import Foundation
import os

public extension URL {
    /// True if this URL points at a YouTube video page.
    var isYouTubeVideo: Bool {
        guard let host = host?.lowercased() else { return false }
        if host == "youtu.be" || host == "www.youtu.be" {
            return !path.isEmpty && path != "/"
        }
        let youtubeHosts: Set<String> = ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"]
        guard youtubeHosts.contains(host) else { return false }
        if path.hasPrefix("/watch") { return true }
        if path.hasPrefix("/shorts/") { return true }
        if path.hasPrefix("/embed/") { return true }
        if path.hasPrefix("/live/") { return true }
        return false
    }

    /// True if this URL is on a host that yt-dlp can fetch from.
    var isYtDlpSupported: Bool {
        if isYouTubeVideo { return true }
        guard let host = host?.lowercased() else { return false }
        let suffixes = [
            "vimeo.com",
            "twitter.com", "x.com", "t.co",
            "tiktok.com",
            "soundcloud.com",
            "facebook.com", "fb.watch",
            "instagram.com",
            "twitch.tv",
            "reddit.com", "v.redd.it",
        ]
        return suffixes.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    /// True for a page as the sites people take links from write its address: https, short, and with nothing in the query
    /// but plain parameters. A program may open one without a question; any other address can carry more than the page it names.
    var isPlainSitePage: Bool {
        guard scheme?.lowercased() == "https", user == nil, password == nil, port == nil, absoluteString.utf8.count <= 250,
              isYtDlpSupported || isYouTubePlaylist else { return false }
        let carried = [query(percentEncoded: false), fragment(percentEncoded: false)].compactMap(\.self).joined()
        return carried.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (scalar.properties.isAlphabetic || scalar.properties.numericType != nil || "-_=&~".unicodeScalars.contains(scalar))
        }
    }

    /// True for an http(s) address with a host: the links a fetch can start from.
    var isWebLink: Bool {
        guard let scheme = scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return host?.isEmpty == false
    }

    /// True for https, and for http to this Mac or the local network, which is all App Transport Security lets through.
    var isTransportAllowed: Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        switch scheme?.lowercased() {
        case "https": return true
        case "http": return LanguageModelProviderChoice.isLoopback(self) || host.hasSuffix(".local")
        default: return false
        }
    }

    /// True for a link that points straight at an audio or video file the file intake takes, which needs no tool to download.
    var isDirectMediaLink: Bool {
        isTransportAllowed && FolderWatcher.isMediaFile(self)
    }
}

#if os(macOS)

/// Downloads a link's audio via `yt-dlp`, the user's own copy or Parola's.
public actor YouTubeAudioSource {
    public let url: URL

    nonisolated let workingDir: URL
    private let locateTool: @Sendable () async -> YtDlpTool?
    private let ffmpegPath: String?
    private let limits: YtDlpRunner.ProgressLimits
    private let clock: any Clock<Duration>

    public init(url: URL, features: FeatureSet = .resolve(), locator: YtDlpLocator = .standard) throws {
        try self.init(
            url: url,
            features: features,
            locateTool: { await locator.locateWorking() },
            limits: .init(),
            clock: SuspendingClock(),
            ffmpegPath: FFmpegTool.locate(searchPath: locator.childSearchPath)
        )
    }

    init(
        url: URL,
        features: FeatureSet,
        tool: YtDlpTool?,
        limits: YtDlpRunner.ProgressLimits,
        clock: any Clock<Duration> = SuspendingClock(),
        ffmpegPath: String? = nil
    ) throws {
        try self.init(
            url: url, features: features, locateTool: { tool }, limits: limits, clock: clock, ffmpegPath: ffmpegPath
        )
    }

    private init(
        url: URL,
        features: FeatureSet,
        locateTool: @escaping @Sendable () async -> YtDlpTool?,
        limits: YtDlpRunner.ProgressLimits,
        clock: any Clock<Duration>,
        ffmpegPath: String?
    ) throws {
        try features.require(.youtube)
        guard url.isWebLink, !url.isYouTubeChannel else {
            if url.isWebLink {
                ParolaLog.notice(.youtube, "URL is a channel, not one page")
            } else {
                ParolaLog.notice(.youtube, "URL is not an http(s) link")
            }
            throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .unsupportedLink))
        }
        self.url = url
        self.locateTool = locateTool
        self.ffmpegPath = ffmpegPath
        self.limits = limits
        self.clock = clock
        self.workingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(LinkDownloadFolders.prefix)\(UUID().uuidString)")
    }

    public func fetch(progress: @escaping @Sendable (LinkFetchEvent) -> Void = { _ in }) async throws -> FetchedMedia {
        guard let tool = await locateTool() else {
            throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .toolMissing, site: site))
        }
        try FileManager.default.createDirectory(at: workingDir, withIntermediateDirectories: true)
        do {
            return try await download(tool: tool, progress: progress)
        } catch {
            try? FileManager.default.removeItem(at: workingDir)
            throw error
        }
    }

    private func download(
        tool: YtDlpTool, progress: @escaping @Sendable (LinkFetchEvent) -> Void
    ) async throws -> FetchedMedia {
        // Progress comes on stdout and post-processing on stderr: forwarding under the lock keeps a late progress line out.
        let processing = OSAllocatedUnfairLock(initialState: false)
        let output = try await YouTubeProcess.fetch(
            tool: tool,
            arguments: Self.arguments(url: url, outputTemplate: workingDir.appendingPathComponent("audio.%(ext)s").path),
            run: .download,
            watch: .progress(limits),
            site: site,
            clock: clock
        ) { line in
            guard let event = line.event else { return }
            processing.withLock { seen in
                if case .processing = event { seen = true }
                if case .downloading = event, seen { return }
                progress(event)
            }
        }
        try Task.checkCancellation()

        guard output.status == 0 else {
            let failure = await YouTubeProcess.failure(
                exitStatus: output.status, stderr: output.stderr, stdout: output.stdoutText, tool: tool, site: site,
                clock: clock
            )
            let error = ParolaError.linkDownloadFailed(failure)
            ParolaLog.error(.youtube, "yt-dlp exited with status \(Int(output.status))", [.error: .error(error)])
            throw error
        }
        guard let path = output.filePath, FileManager.default.fileExists(atPath: path) else {
            throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .noAudio, site: site))
        }
        let metadata = output.metadata ?? LinkMetadata()
        let converter = LinkAudioConverter(ffmpegPath: ffmpegPath, site: site, clock: clock)
        let file = try await converter.openableFile(
            from: URL(fileURLWithPath: path), budget: limits.processing(mediaSeconds: metadata.duration), progress: progress
        )
        try Task.checkCancellation()
        return FetchedMedia(fileURL: file, metadata: metadata, workingDirectory: workingDir)
    }

    /// Formats macOS reads, and no `-x`, so yt-dlp itself never needs ffmpeg.
    static func arguments(url: URL, outputTemplate: String) -> [String] {
        [
            "-f", "bestaudio[ext=m4a]/bestaudio[ext=mp4]/bestaudio[ext=mp3]/best[ext=mp4]/bestaudio/best",
            // An external downloader from the user's yt-dlp config reports no progress for the watchdog to see.
            "--downloader", "native",
            "--no-playlist",
            // `--no-playlist` only picks the video out of an address that names both; a page that is only a list gives its first.
            "--playlist-items", "1",
            "--socket-timeout", "30",
            "--progress",
            "--newline",
            "--progress-delta", "1",
            "--progress-template", YtDlpLine.progressTemplate,
            "--progress-template", YtDlpLine.processingTemplate,
            "--print", YtDlpLine.metadataTemplate,
            "--print", YtDlpLine.fileTemplate,
            "-o", outputTemplate,
            url.absoluteString,
        ]
    }

    private var site: String? { LinkDownloadFailure.site(for: url) }
}

#endif
