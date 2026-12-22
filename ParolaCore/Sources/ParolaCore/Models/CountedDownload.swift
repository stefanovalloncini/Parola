import Foundation

/// Downloads one file and reports its bytes as they land. The async `URLSession.download` calls
/// never deliver `didWriteData`, to the task's delegate or the session's, so a progress bar fed by
/// them stood still for the whole of a file and then jumped.
enum CountedDownload {
    /// The file is the caller's to move or remove. `place`, the resume data of an earlier try, goes on from there and `request` isn't sent.
    static func run(
        _ request: URLRequest,
        resuming place: Data? = nil,
        session: URLSession,
        onWritten: @escaping @Sendable (Int64) -> Void
    ) async throws -> (URL, URLResponse) {
        try await run(request, resuming: place, session: session, allowsRedirect: { _ in true }) { written, _ in onWritten(written) }
    }

    /// A redirect `allowsRedirect` refuses is not followed: the task ends with the redirect's own response.
    /// `expected` is zero or negative when the server doesn't say how big the file is.
    static func run(
        _ request: URLRequest,
        resuming place: Data? = nil,
        session: URLSession,
        allowsRedirect: @escaping @Sendable (URL) -> Bool,
        onProgress: @escaping @Sendable (_ written: Int64, _ expected: Int64) -> Void
    ) async throws -> (URL, URLResponse) {
        let tracker = Tracker(allowsRedirect: allowsRedirect, onProgress: onProgress)
        let task = place.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: request)
        task.delegate = tracker
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                tracker.install(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    // @unchecked is safe: the continuation and the kept file sit behind `lock`, and the closures are immutable.
    private final class Tracker: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let onProgress: @Sendable (Int64, Int64) -> Void
        private let allowsRedirect: @Sendable (URL) -> Bool
        private let lock = NSLock()
        private var continuation: CheckedContinuation<(URL, URLResponse), any Error>?
        private var kept: Result<URL, any Error>?

        init(
            allowsRedirect: @escaping @Sendable (URL) -> Bool,
            onProgress: @escaping @Sendable (Int64, Int64) -> Void
        ) {
            self.allowsRedirect = allowsRedirect
            self.onProgress = onProgress
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            guard let target = request.url, allowsRedirect(target) else { return nil }
            return request
        }

        func install(_ continuation: CheckedContinuation<(URL, URLResponse), any Error>) {
            lock.withLock { self.continuation = continuation }
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            onProgress(totalBytesWritten, totalBytesExpectedToWrite)
        }

        /// The system deletes `location` as soon as this returns, so the file moves out first.
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            let target = FileManager.default.temporaryDirectory
                .appendingPathComponent("parola-download-\(UUID().uuidString)", isDirectory: false)
            let result = Result { try FileManager.default.moveItem(at: location, to: target) }.map { target }
            lock.withLock { kept = result }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let (continuation, kept) = lock.withLock { () -> (CheckedContinuation<(URL, URLResponse), any Error>?, Result<URL, any Error>?) in
                defer { self.continuation = nil }
                return (self.continuation, self.kept)
            }
            guard let continuation else { return }
            if let error {
                if case .success(let file) = kept { try? FileManager.default.removeItem(at: file) }
                continuation.resume(throwing: error)
                return
            }
            switch (kept, task.response) {
            case (.success(let file), let response?):
                continuation.resume(returning: (file, response))
            case (.failure(let moveError), _):
                continuation.resume(throwing: moveError)
            default:
                if case .success(let file) = kept { try? FileManager.default.removeItem(at: file) }
                continuation.resume(throwing: URLError(.badServerResponse))
            }
        }
    }
}
