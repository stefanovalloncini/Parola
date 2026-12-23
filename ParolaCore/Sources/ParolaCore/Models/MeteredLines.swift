import Foundation

/// Whether a model download may use an expensive or limited connection, for the task that runs it. The download lanes of the apps
/// say no until the person agrees.
public enum MeteredLines {
    @TaskLocal public static var allowed = true
}

extension URLRequest {
    /// A request for a file or a listing of a download, never answered from the cache.
    static func download(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.allowsExpensiveNetworkAccess = MeteredLines.allowed
        request.allowsConstrainedNetworkAccess = MeteredLines.allowed
        return request
    }
}
