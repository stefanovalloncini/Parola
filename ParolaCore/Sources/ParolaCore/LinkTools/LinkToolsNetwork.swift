#if os(macOS)
import Foundation

/// What the installer needs from the network, so its checks run against releases made in memory.
public protocol LinkToolsNetwork: Sendable {
    /// The tag of the latest release of a GitHub repository, e.g. `yt-dlp/yt-dlp`.
    func latestTag(of repository: String) async throws -> String

    /// Saves what `url` serves at `file`. `expected` is nil when the server doesn't say how big it is.
    func download(
        _ url: URL, to file: URL, progress: @escaping @Sendable (_ written: Int64, _ expected: Int64?) -> Void
    ) async throws
}

/// GitHub's releases over HTTPS, from `github.com` and `*.githubusercontent.com` only.
public struct GitHubReleaseNetwork: LinkToolsNetwork {
    private let session: URLSession

    /// Off, a hotspot or Low Data Mode keeps the request from starting, which is what a background update wants.
    public init(allowsCostlyNetwork: Bool = true) {
        session = allowsCostlyNetwork ? Self.standardSession : Self.economicalSession
    }

    private static let standardSession = makeSession(allowsCostlyNetwork: true)
    private static let economicalSession = makeSession(allowsCostlyNetwork: false)

    private static func makeSession(allowsCostlyNetwork: Bool) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 3600
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.allowsExpensiveNetworkAccess = allowsCostlyNetwork
        configuration.allowsConstrainedNetworkAccess = allowsCostlyNetwork
        return URLSession(configuration: configuration)
    }

    private static let userAgent = "Parola/\(Parola.version)"

    public func latestTag(of repository: String) async throws -> String {
        guard let url = URL(string: "https://github.com/\(repository)/releases/latest") else {
            throw LinkToolsFailure.refused(httpStatus: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let response: URLResponse
        do {
            (_, response) = try await session.data(for: request, delegate: ProgressTrackingDelegate(
                allowsRedirect: Self.isAllowed, onProgress: { _, _ in }
            ))
        } catch {
            throw Self.failure(from: error)
        }
        let final = try Self.checked(response)
        let components = final.pathComponents
        guard components.count >= 2, components[components.count - 2] == "tag",
              LinkToolRelease.isPlausible(tag: components[components.count - 1])
        else { throw LinkToolsFailure.refused(httpStatus: nil) }
        return components[components.count - 1]
    }

    public func download(
        _ url: URL, to file: URL, progress: @escaping @Sendable (_ written: Int64, _ expected: Int64?) -> Void
    ) async throws {
        guard Self.isAllowed(url) else { throw LinkToolsFailure.refused(httpStatus: nil) }
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let delegate = ProgressTrackingDelegate(allowsRedirect: Self.isAllowed) { written, expected in
            progress(written, expected > 0 ? expected : nil)
        }
        let temporary: URL
        let response: URLResponse
        do {
            (temporary, response) = try await session.download(for: request, delegate: delegate)
        } catch {
            throw Self.failure(from: error)
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        _ = try Self.checked(response)
        do {
            try HuggingFaceDownloader.install(from: temporary, to: file)
        } catch {
            throw LinkToolsFailure.cannotSave(detail: error.localizedDescription)
        }
    }

    /// HTTPS, and a host GitHub serves releases and their files from.
    static func isAllowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == "github.com" || host.hasSuffix(".githubusercontent.com")
    }

    /// The URL the answer came from, once it's a success from an allowed host.
    private static func checked(_ response: URLResponse) throws -> URL {
        guard let http = response as? HTTPURLResponse, let final = http.url, isAllowed(final) else {
            throw LinkToolsFailure.refused(httpStatus: nil)
        }
        guard (200..<300).contains(http.statusCode) else { throw LinkToolsFailure.refused(httpStatus: http.statusCode) }
        return final
    }

    private static func failure(from error: any Error) -> any Error {
        if isCancellation(error) { return CancellationError() }
        return error is LinkToolsFailure ? error : LinkToolsFailure.unreachable
    }
}
#endif
