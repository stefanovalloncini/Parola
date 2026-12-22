import Foundation
import os

/// The reply stopped at the model's length limit, so what arrived is not the whole text. A stream throws it after its last piece.
public struct ReplyCutOff: LocalizedError, Equatable, Sendable {
    public init() {}

    public var errorDescription: String? { "The reply was cut off because it got too long." }
}

/// What a line of a streamed reply says, or the body of a reply sent in one piece.
struct ReplyPiece: Equatable, Sendable {
    enum End: Equatable, Sendable {
        case whole
        case cutOff
        case failed(String)
    }

    var text = ""
    var end: End?

    static let ignore = ReplyPiece()
    static func text(_ text: String) -> ReplyPiece { ReplyPiece(text: text) }
    static func streamError(_ message: String) -> ReplyPiece { ReplyPiece(end: .failed(message)) }
}

/// Reads one reply from a model server as it is written. A slow reply is waited for as long as it goes on; only silence ends it.
struct ReplyReader: Sendable {
    /// How long a server may say nothing: until its first words it may be loading the model or reasoning.
    struct Silence: Sendable {
        var beforeText = Duration.seconds(300)
        var afterText = Duration.seconds(60)
    }

    enum Failure: Error {
        case refused(status: Int, body: String)
        case streamError(String)
        case malformed
    }

    static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = Double(Silence().beforeText.components.seconds)
        config.timeoutIntervalForResource = 3600
        return URLSession(configuration: config)
    }()

    let session: URLSession
    var silence = Silence()
    /// Nil for a line that is no part of a stream.
    let parseLine: @Sendable (String) -> ReplyPiece?
    /// Reads a reply sent in one piece, by a server that doesn't stream.
    var parseBody: @Sendable (Data) -> ReplyPiece? = { _ in nil }

    /// Hands each piece of text to `emit` as it arrives, and returns only when the server said the reply is whole.
    func read(_ request: URLRequest, emit: @escaping @Sendable (String) -> Void) async throws {
        let heard = OSAllocatedUnfairLock(initialState: (at: SuspendingClock.now, limit: silence.beforeText))
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                defer { group.cancelAll() }
                group.addTask {
                    try await receive(request) { text in
                        heard.withLock { $0 = (.now, text.isEmpty ? $0.limit : silence.afterText) }
                        if !text.isEmpty { emit(text) }
                    }
                }
                group.addTask {
                    while true {
                        let due = heard.withLock { $0.at.advanced(by: $0.limit) }
                        guard SuspendingClock.now < due else { throw URLError(.timedOut) }
                        try await Task.sleep(until: due, clock: .suspending)
                    }
                }
                _ = try await group.next()
            }
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }

    /// `heard` gets the text of every line, empty for one that only shows the server is still at work.
    private func receive(_ request: URLRequest, heard: (String) -> Void) async throws {
        let (bytes, response) = try await session.bytes(for: request, delegate: SameHostRedirects())
        guard let http = response as? HTTPURLResponse else { throw Failure.malformed }
        guard (200..<300).contains(http.statusCode) else {
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count >= 8 * 1024 { break }
            }
            throw Failure.refused(status: http.statusCode, body: String(decoding: body, as: UTF8.self))
        }
        heard("")
        var streamed = false
        var end: ReplyPiece.End?
        var body = Data()
        func take(_ line: Data) throws {
            guard let piece = parseLine(String(decoding: line, as: UTF8.self)) else {
                if !streamed { body += line + [0x0A] }
                return heard("")
            }
            streamed = true
            heard(piece.text)
            if case .failed(let message) = piece.end { throw Failure.streamError(message) }
            if end != .cutOff { end = piece.end ?? end }
        }
        var line = Data()
        // `bytes.lines` also breaks at U+2028 and U+0085, which JSON text may hold as they are.
        for try await byte in bytes {
            guard byte == 0x0A else {
                line.append(byte)
                continue
            }
            try take(line)
            line.removeAll(keepingCapacity: true)
        }
        try take(line)
        if !streamed, let piece = parseBody(body) {
            heard(piece.text)
            end = piece.end
        }
        switch end {
        case .whole: return
        case .cutOff: throw ReplyCutOff()
        case .failed(let message): throw Failure.streamError(message)
        case nil: throw Failure.malformed
        }
    }

    // MARK: - Shapes of a reply

    /// The whole text of what `read` hands over piece by piece.
    static func whole(_ read: (@escaping @Sendable (String) -> Void) async throws -> Void) async throws -> String {
        let text = OSAllocatedUnfairLock(initialState: "")
        try await read { piece in text.withLock { $0 += piece } }
        return text.withLock { $0 }
    }

    static func stream(
        _ read: @escaping @Sendable (@escaping @Sendable (String) -> Void) async throws -> Void
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await read { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
