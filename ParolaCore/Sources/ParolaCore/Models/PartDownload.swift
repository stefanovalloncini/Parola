import Foundation
import os

/// Downloads one file into a file of its own on the disk it will live on, going on from the bytes that file already holds.
/// A pause, a quit, a crash or a restart costs nothing that had landed.
enum PartDownload {
    /// Test seam: a disk that takes no more bytes.
    @TaskLocal static var write: @Sendable (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }

    struct Answer: Sendable {
        var status: Int
        /// The seconds a server that refuses asks to be left alone.
        var retryAfter: TimeInterval?
    }

    /// `part` holds the file's bytes only after a success. `onWritten` counts the bytes held before, too.
    static func run(
        _ url: URL, into part: URL, session: URLSession, onWritten: @escaping @Sendable (Int64) -> Void
    ) async throws -> Answer {
        let writer = try Writer(part: part, onWritten: onWritten)
        var request = URLRequest.download(url)
        // A compressed answer is unpacked on the way in, and a range of it would count other bytes than the file's.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if writer.held > 0 { request.setValue("bytes=\(writer.held)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        task.delegate = writer
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                writer.install(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    // @unchecked is safe: the session sends one message at a time and nothing else touches the state but `end`, which has a lock.
    private final class Writer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let held: Int64
        private let handle: FileHandle
        private let onWritten: @Sendable (Int64) -> Void
        private let write = PartDownload.write
        private let ending = OSAllocatedUnfairLock(initialState: Ending())
        private var written: Int64
        private var refused: Answer?
        private var failure: (any Error)?

        /// A cancel can end the request before anyone waits for its result.
        private struct Ending {
            var continuation: CheckedContinuation<Answer, any Error>?
            var result: Result<Answer, any Error>?
        }

        init(part: URL, onWritten: @escaping @Sendable (Int64) -> Void) throws {
            if !FileManager.default.fileExists(atPath: part.path) {
                try Data().write(to: part)
            }
            handle = try FileHandle(forWritingTo: part)
            held = Int64(try handle.seekToEnd())
            written = held
            self.onWritten = onWritten
        }

        func install(_ continuation: CheckedContinuation<Answer, any Error>) {
            let early = ending.withLock { ending in
                if ending.result == nil { ending.continuation = continuation }
                return ending.result
            }
            if let early { continuation.resume(with: early) }
        }

        private func end(_ result: Result<Answer, any Error>) {
            let continuation = ending.withLock { ending in
                defer { ending = Ending(result: ending.result ?? result) }
                return ending.continuation
            }
            continuation?.resume(with: result)
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            let http = response as? HTTPURLResponse
            guard let status = http?.statusCode, (200..<300).contains(status) else {
                refused = Answer(status: http?.statusCode ?? -1, retryAfter: http.flatMap(ModelDownloadFailure.retryAfter))
                completionHandler(.cancel)
                return
            }
            // A server that doesn't go on from where it was asked to sends the whole file again.
            if held > 0, status != 206 || !Self.starts(http, at: held) {
                do {
                    try handle.truncate(atOffset: 0)
                    written = 0
                } catch {
                    failure = error
                    completionHandler(.cancel)
                    return
                }
                guard status != 206 else {
                    failure = URLError(.badServerResponse)
                    completionHandler(.cancel)
                    return
                }
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard failure == nil else { return }
            do {
                try write(handle, data)
                written += Int64(data.count)
                onWritten(written)
            } catch {
                failure = error
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            try? handle.close()
            if let failure {
                end(.failure(failure))
            } else if let refused {
                end(.success(refused))
            } else if let error {
                end(.failure(error))
            } else {
                end(.success(Answer(status: (task.response as? HTTPURLResponse)?.statusCode ?? -1)))
            }
        }

        /// `Content-Range: bytes 1000-1999/2000`. A 206 without the header is taken at its word.
        private static func starts(_ response: HTTPURLResponse?, at offset: Int64) -> Bool {
            guard let range = response?.value(forHTTPHeaderField: "Content-Range") else { return true }
            return range.drop { !$0.isNumber }.prefix { $0.isNumber } == "\(offset)"
        }
    }
}
