import Foundation

/// Runs work that reports its own progress and gives up on it once it has gone quiet: every beat
/// starts the wait over. Like `AsyncTimeout`, the work is cancelled and abandoned rather than
/// awaited, so a call wedged in the kernel can't hold the caller; a cancel of the caller ends the
/// wait at once the same way.
enum StallDeadline {
    /// Nil when `limit` passed with no beat from the work.
    static func run<T: Sendable>(
        quietFor limit: Duration,
        clock: any Clock<Duration>,
        operation: @escaping @Sendable (_ beat: @escaping @Sendable () -> Void) async throws -> T
    ) async throws -> T? {
        let race = Race<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                race.start(continuation)
                let work = Task {
                    do {
                        let value = try await operation { race.beat() }
                        race.finish(.success(value))
                    } catch {
                        race.finish(.failure(error))
                    }
                }
                let watch = Task {
                    var seen = race.beats
                    while true {
                        do { try await clock.sleep(for: limit, tolerance: nil) } catch { return }
                        let now = race.beats
                        if now == seen { break }
                        seen = now
                    }
                    race.finish(.success(nil))
                }
                race.hold(work: work, watch: watch)
            }
        } onCancel: {
            race.finish(.failure(CancellationError()))
        }
    }

    // @unchecked is safe: every field is read and written under `lock`.
    private final class Race<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T?, any Error>?
        private var outcome: Result<T?, any Error>?
        private var tasks: [Task<Void, Never>] = []
        private var count = 0

        var beats: Int { lock.withLock { count } }

        func beat() { lock.withLock { count += 1 } }

        func start(_ continuation: CheckedContinuation<T?, any Error>) {
            let early = lock.withLock { () -> Result<T?, any Error>? in
                if outcome == nil { self.continuation = continuation }
                return outcome
            }
            if let early { continuation.resume(with: early) }
        }

        func hold(work: Task<Void, Never>, watch: Task<Void, Never>) {
            let finished = lock.withLock { () -> Bool in
                tasks = [work, watch]
                return outcome != nil
            }
            if finished {
                work.cancel()
                watch.cancel()
            }
        }

        /// The first outcome wins; the losing task is cancelled.
        func finish(_ result: Result<T?, any Error>) {
            let claimed = lock.withLock { () -> (CheckedContinuation<T?, any Error>?, [Task<Void, Never>])? in
                guard outcome == nil else { return nil }
                outcome = result
                defer { continuation = nil }
                return (continuation, tasks)
            }
            guard let (continuation, tasks) = claimed else { return }
            for task in tasks { task.cancel() }
            continuation?.resume(with: result)
        }
    }
}
