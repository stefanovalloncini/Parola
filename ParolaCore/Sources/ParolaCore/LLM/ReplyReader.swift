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
        case declined
        case failed(String)
        case unreadable
    }

    var text = ""
    /// The model is reasoning: no text yet, but the reply moves on.
    var reasons = false
    var end: End?
    /// Nothing follows, even when the server leaves the connection open.
    var isLast = false

    static let ignore = ReplyPiece()
    static func text(_ text: String) -> ReplyPiece { ReplyPiece(text: text) }
    static func streamError(_ message: String) -> ReplyPiece { ReplyPiece(end: .failed(message)) }

    /// The error a server put in `payload`, in its own words when they can be read.
    static func streamError(in payload: Data) -> ReplyPiece {
        .streamError(ServerErrorBody.message(in: String(decoding: payload, as: UTF8.self)) ?? FixedFailureText.streamError)
    }
}

/// Reads one reply from a model server as it is written. A slow reply is waited for as long as it goes on; only silence ends it.
struct ReplyReader: Sendable {
    /// How long a reply may stand still. Until its first words the server may be loading the model, and a ping shows it
    /// is there; after them only text and reasoning count.
    struct Silence: Sendable {
        var beforeText = Duration.seconds(300)
        var beforeTextWithPings = Duration.seconds(600)
        var afterText = Duration.seconds(60)
    }

    enum Failure: Error {
        case refused(status: Int, body: String)
        case declined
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

    private struct Progress {
        var movedOn = SuspendingClock.now
        var heard = SuspendingClock.now
        var hasText = false

        mutating func note(_ piece: ReplyPiece) {
            heard = .now
            if piece.reasons || !piece.text.isEmpty { movedOn = heard }
            if !piece.text.isEmpty { hasText = true }
        }

        func deadline(_ silence: Silence) -> SuspendingClock.Instant {
            hasText
                ? movedOn.advanced(by: silence.afterText)
                : min(heard.advanced(by: silence.beforeText), movedOn.advanced(by: silence.beforeTextWithPings))
        }
    }

    /// Hands each piece of text to `emit` as it arrives, and returns only when the server said the reply is whole and it holds a word.
    func read(_ request: URLRequest, emit: @escaping @Sendable (String) -> Void) async throws {
        let progress = OSAllocatedUnfairLock(initialState: Progress())
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                defer { group.cancelAll() }
                group.addTask {
                    try await receive(request) { piece in
                        progress.withLock { $0.note(piece) }
                        if !piece.text.isEmpty { emit(piece.text) }
                    }
                }
                group.addTask {
                    while true {
                        let deadline = progress.withLock { $0.deadline(silence) }
                        guard SuspendingClock.now < deadline else {
                            // The server answered, so it is the reply that stopped.
                            throw progress.withLock { $0.hasText } ? Failure.streamError(FixedFailureText.streamError) : URLError(.timedOut)
                        }
                        // The first words bring the deadline forward, so no sleep outlasts the shorter limit.
                        try await Task.sleep(until: min(deadline, .now + silence.afterText), clock: .suspending)
                    }
                }
                _ = try await group.next()
            }
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }

    /// `heard` gets every line, an empty piece for one that only shows the server is there.
    private func receive(_ request: URLRequest, heard: (ReplyPiece) -> Void) async throws {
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
        heard(.ignore)
        var streamed = false
        var end: ReplyPiece.End?
        var body = Data()
        var hasWords = false
        func hear(_ piece: ReplyPiece) {
            if piece.text.contains(where: { !$0.isWhitespace }) { hasWords = true }
            heard(piece)
        }
        /// Whether the line was the reply's last.
        func take(_ line: Data) throws -> Bool {
            guard let piece = parseLine(String(decoding: line, as: UTF8.self)) else {
                if !streamed { body += line + [0x0A] }
                heard(.ignore)
                return false
            }
            streamed = true
            hear(piece)
            switch piece.end {
            case .unreadable where end == nil: throw Failure.malformed
            case .failed(let message): throw Failure.streamError(message)
            case .whole where end != nil, .unreadable, nil: break
            case let said: end = said
            }
            return piece.isLast
        }
        var line = Data()
        var finished = false
        // `bytes.lines` also breaks at U+2028 and U+0085, which JSON text may hold as they are.
        for try await byte in bytes {
            guard byte == 0x0A else {
                line.append(byte)
                continue
            }
            finished = try take(line)
            line.removeAll(keepingCapacity: true)
            if finished { break }
        }
        if finished {
            bytes.task.cancel()
        } else {
            _ = try take(line)
        }
        if !streamed, let piece = parseBody(body) {
            hear(piece)
            end = piece.end
        }
        switch end {
        case .whole where hasWords: return
        case .cutOff: throw ReplyCutOff()
        case .declined: throw Failure.declined
        case .failed(let message): throw Failure.streamError(message)
        case .whole, .unreadable, nil: throw Failure.malformed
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
