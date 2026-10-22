#if os(macOS)
import Foundation

/// Downloads a link that points straight at an audio or video file. URLSession does it, so no tool is needed.
public struct DirectMediaFetcher: Sendable {
    private static let stallSeconds = 60
    private static let ceilingSeconds = 4 * 3600

    private let session: URLSession
    private let ffmpegPath: String?
    private let clock: any Clock<Duration>
    private let stallSeconds: Int
    private let ceilingSeconds: Int

    public init(ffmpegPath: String? = nil) {
        self.init(session: Self.standardSession, ffmpegPath: ffmpegPath, clock: ContinuousClock())
    }

    init(
        session: URLSession,
        ffmpegPath: String?,
        clock: any Clock<Duration>,
        stallSeconds: Int = Self.stallSeconds,
        ceilingSeconds: Int = Self.ceilingSeconds
    ) {
        self.session = session
        self.ffmpegPath = ffmpegPath
        self.clock = clock
        self.stallSeconds = stallSeconds
        self.ceilingSeconds = ceilingSeconds
    }

    /// A download that gets no data for a minute stalls, and one that runs for four hours, yt-dlp's own limit, stops.
    private static let standardSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = TimeInterval(stallSeconds)
        configuration.timeoutIntervalForResource = TimeInterval(ceilingSeconds)
        return URLSession(configuration: configuration)
    }()

    public func fetchAudio(url: URL, progress: @escaping @Sendable (LinkFetchEvent) -> Void) async throws -> FetchedMedia {
        guard url.isDirectMediaLink else {
            throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .unsupportedLink))
        }
        let workingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(LinkDownloadFolders.prefix)\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workingDir, withIntermediateDirectories: true)
        do {
            return try await download(url, into: workingDir, progress: progress)
        } catch {
            try? FileManager.default.removeItem(at: workingDir)
            throw error
        }
    }

    private func download(
        _ url: URL, into workingDir: URL, progress: @escaping @Sendable (LinkFetchEvent) -> Void
    ) async throws -> FetchedMedia {
        let site = LinkDownloadFailure.site(for: url)
        var metadata = LinkMetadata(title: Self.title(fromFileName: url.lastPathComponent), webpageURL: url)
        progress(.metadata(metadata))

        let report = DownloadProgressGate.gating { progress(.downloading(fraction: $0)) }
        let delegate = ProgressTrackingDelegate(allowsRedirect: { $0.isTransportAllowed }) { written, expected in
            if expected > 0 { report(Double(written) / Double(expected)) }
        }
        let started = ContinuousClock.now
        let temporary: URL
        let response: URLResponse
        do {
            (temporary, response) = try await session.download(for: URLRequest(url: url), delegate: delegate)
        } catch {
            throw failure(from: error, site: site, elapsed: ContinuousClock.now - started)
        }
        defer { try? FileManager.default.removeItem(at: temporary) }

        guard let http = response as? HTTPURLResponse else {
            throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .refused(httpStatus: nil), site: site))
        }
        guard (200..<300).contains(http.statusCode) else {
            ParolaLog.error(.youtube, "the direct download was answered with HTTP \(http.statusCode)")
            throw Self.failure(status: http.statusCode, site: site)
        }
        if http.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("text/") == true {
            throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .noAudio, site: site))
        }
        if let suggested = response.suggestedFilename, let title = Self.title(fromFileName: suggested) {
            metadata.title = title
        }

        let target = workingDir.appendingPathComponent("audio.\(url.pathExtension.lowercased())")
        do {
            try HuggingFaceDownloader.install(from: temporary, to: target)
        } catch {
            throw ParolaError.ioError(error.localizedDescription)
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? 0
        guard size > 0 else {
            throw ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .noAudio, site: site))
        }
        report(1)

        let converter = LinkAudioConverter(ffmpegPath: ffmpegPath, site: site, clock: clock)
        let file = try await converter.openableFile(
            from: target, budget: YtDlpRunner.ProgressLimits().processing(mediaSeconds: nil), progress: progress
        )
        try Task.checkCancellation()
        return FetchedMedia(fileURL: file, metadata: metadata, workingDirectory: workingDir)
    }

    private func failure(from error: any Error, site: String?, elapsed: Duration) -> any Error {
        if isCancellation(error) { return CancellationError() }
        guard let urlError = error as? URLError else { return error }
        ParolaLog.error(.youtube, "the direct download failed", [.error: .error(error)])
        switch urlError.code {
        case .timedOut:
            let ranOutOfTime = elapsed >= .seconds(ceilingSeconds - 1)
            let reason: LinkDownloadFailure.Reason = ranOutOfTime
                ? .timedOut(seconds: ceilingSeconds) : .stalled(seconds: stallSeconds)
            return ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: reason, site: site))
        case .badURL, .unsupportedURL:
            return ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .unsupportedLink, site: site))
        case .cannotCreateFile, .cannotWriteToFile, .cannotOpenFile, .cannotMoveFile, .cannotRemoveFile:
            return ParolaError.ioError(urlError.localizedDescription)
        default:
            return ParolaError.linkDownloadFailed(LinkDownloadFailure(reason: .unreachable, site: site))
        }
    }

    private static func failure(status: Int, site: String?) -> ParolaError {
        let reason: LinkDownloadFailure.Reason = switch status {
        case 404, 410: .unavailable(.removed)
        default: .refused(httpStatus: status)
        }
        return .linkDownloadFailed(LinkDownloadFailure(reason: reason, site: site))
    }

    /// A file's name without its extension, for a title; nil when nothing is left of it.
    static func title(fromFileName name: String) -> String? {
        let bare = (name as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        return bare.isEmpty ? nil : bare
    }
}
#endif
