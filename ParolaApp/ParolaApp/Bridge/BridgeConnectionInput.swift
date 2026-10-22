import Foundation
import Network

/// A connection's reads, one open at a time. A read starts when the connection loop wants more bytes, or when a running wait has to notice its client leave.
@MainActor
final class BridgeConnectionInput {
    struct Chunk: Sendable {
        let data: Data?
        let isComplete: Bool
    }

    enum Event: Sendable {
        case chunk(Chunk)
        case failed(any Error)

        var endsConnection: Bool {
            switch self {
            case .failed: true
            case .chunk(let chunk): chunk.isComplete
            }
        }
    }

    private let connection: NWConnection
    private let onEnd: @MainActor () -> Void
    private var reading = false
    private var watching = false
    private var arrived: Event?
    private var waiting: CheckedContinuation<Event, Never>?

    init(_ connection: NWConnection, onEnd: @escaping @MainActor () -> Void) {
        self.connection = connection
        self.onEnd = onEnd
    }

    func next() async -> Event {
        if let event = arrived {
            arrived = nil
            return event
        }
        return await withCheckedContinuation { continuation in
            waiting = continuation
            startReading()
        }
    }

    /// While watching, an end of stream or an error calls `onEnd`; bytes that arrive wait for `next()`.
    func watch() {
        watching = true
        if arrived == nil { startReading() }
    }

    func unwatch() {
        watching = false
    }

    private func startReading() {
        guard !reading else { return }
        reading = true
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            let event: Event = error.map { .failed($0) } ?? .chunk(Chunk(data: data, isComplete: isComplete))
            Task { @MainActor in self?.deliver(event) }
        }
    }

    private func deliver(_ event: Event) {
        reading = false
        if let continuation = waiting {
            waiting = nil
            continuation.resume(returning: event)
            return
        }
        arrived = event
        if watching, event.endsConnection { onEnd() }
    }
}
