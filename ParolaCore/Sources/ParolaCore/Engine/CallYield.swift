import Foundation
import os

/// While the user is on a call, a long file run decodes fewer chunks at a time at background priority, so the call keeps
/// the cores and the GPU it needs. The front end says when a call starts and ends, and hears whether a run is slowed.
public final class CallYield: Sendable {
    public static let shared = CallYield()

    /// Chunks decoded at once while a call is on; a run with no call decodes as many as its options say.
    public static let callWorkers = 2
    public static let callPriority = TaskPriority.background

    public struct State: Sendable, Equatable {
        public var callActive = false
        public var runs = 0

        public init(callActive: Bool = false, runs: Int = 0) {
            self.callActive = callActive
            self.runs = runs
        }

        public var slowsRuns: Bool { callActive && runs > 0 }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let observer = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    public init() {}

    public var current: State { state.withLock { $0 } }

    /// Told of every change, from whichever thread made it, and reads `current` for it: two changes can tell it out of order. One observer at a time.
    public func observe(_ handler: (@Sendable () -> Void)?) {
        observer.withLock { $0 = handler }
    }

    public func setCallActive(_ active: Bool) {
        change { $0.callActive = active }
    }

    /// Counts runs another process decodes, `delta` at a time as they start and end, since only the front end hears calls.
    public func countRuns(_ delta: Int) {
        guard delta != 0 else { return }
        change { $0.runs += delta }
    }

    /// Counts a run that yields for as long as `body` runs, so the front end listens for calls only then.
    nonisolated(nonsending) public func during<R>(_ body: () async throws -> R) async rethrows -> R {
        change { $0.runs += 1 }
        defer { change { $0.runs -= 1 } }
        return try await body()
    }

    /// `body` over `0..<count` in turns of `size`. While a call is on, each turn takes at most `callWorkers` and runs at
    /// `callPriority`; whether one is on is read again before every turn. With `opening`, the first turn takes that many and
    /// each one after it twice as many, up to `size`: a turn's results all come at its end, so a small one shows something soon.
    func paced<R: Sendable>(
        count: Int, size: Int, opening: Int? = nil, _ body: @escaping @Sendable (Range<Int>) async -> [R]
    ) async -> [R] {
        var results: [R] = []
        var first = 0
        let limit = max(1, size)
        var size = opening.map { min(limit, max(1, $0)) } ?? limit
        while first < count {
            let yielding = current.callActive
            let turn = first..<min(count, first + (yielding ? min(size, Self.callWorkers) : size))
            results += yielding ? await Self.lowered { await body(turn) } : await body(turn)
            first = turn.upperBound
            size = min(limit, size * 2)
        }
        return results
    }

    /// Detached so the run's own priority doesn't carry over, and awaited through a continuation so awaiting doesn't raise it back.
    private static func lowered<R: Sendable>(_ body: @escaping @Sendable () async -> R) async -> R {
        let windows = LanguageHearingKit.windows
        let kept = LanguageHearingKit.kept
        let task = Task.detached(priority: callPriority) {
            await LanguageHearingKit.$windows.withValue(windows) {
                await LanguageHearingKit.$kept.withValue(kept) { await body() }
            }
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Task.detached(priority: callPriority) { continuation.resume(returning: await task.value) }
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func change(_ edit: @Sendable (inout State) -> Void) {
        let changed = state.withLock { state -> Bool in
            let before = state
            edit(&state)
            return before != state
        }
        guard changed else { return }
        observer.withLock { $0 }?()
    }
}
