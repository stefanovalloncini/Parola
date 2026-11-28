import Foundation
import os

/// Races async work against a deadline without waiting for the loser: a structured
/// task-group race still awaits its cancelled child, so work that ignores cancellation
/// (a hung AX round-trip, a wedged model call) would hold the caller past the timeout.
/// On timeout the work task is cancelled and abandoned — it may run to completion in
/// the background, and callers accept that leak. A cancel of the caller reaches the work,
/// and work that ignores it still ends the wait at the deadline: a caller that reads nil
/// as a timeout checks for its own cancel first.
public enum AsyncTimeout {
    public static func run<T: Sendable>(
        _ timeout: Duration,
        clock: any Clock<Duration> = ContinuousClock(),
        operation: @escaping @Sendable () async -> T
    ) async -> T? {
        let race = Race()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let work = Task {
                    let value = await operation()
                    if race.claim() { continuation.resume(returning: value) }
                }
                let timer = Task {
                    guard (try? await clock.sleep(for: timeout, tolerance: nil)) != nil, race.claim() else { return }
                    continuation.resume(returning: nil)
                }
                race.hold(work: work, timer: timer)
            }
        } onCancel: {
            race.cancelWork()
        }
    }

    private final class Race: Sendable {
        private struct State {
            var claimed = false
            var cancelled = false
            var work: Task<Void, Never>?
            var timer: Task<Void, Never>?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func hold(work: Task<Void, Never>, timer: Task<Void, Never>) {
            let (claimed, cancelled) = state.withLock { state in
                state.work = work
                state.timer = timer
                return (state.claimed, state.cancelled)
            }
            if claimed {
                work.cancel()
                timer.cancel()
            } else if cancelled {
                work.cancel()
            }
        }

        /// The first caller wins, and the work and the timer are both cancelled.
        func claim() -> Bool {
            let tasks = state.withLock { state -> [Task<Void, Never>]? in
                guard !state.claimed else { return nil }
                state.claimed = true
                return [state.work, state.timer].compactMap { $0 }
            }
            guard let tasks else { return false }
            for task in tasks { task.cancel() }
            return true
        }

        func cancelWork() {
            let work = state.withLock { state in
                state.cancelled = true
                return state.work
            }
            work?.cancel()
        }
    }
}
