import Foundation
@_exported import ParolaTestSupport
import Testing
import os

/// For state no event announces: re-checks it on a short interval under the same guards as `Awaitable.wait`.
@discardableResult
func pollUntil(
    _ description: String,
    timeout: Duration = .seconds(120),
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !Task.isCancelled, ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    if await condition() { return true }
    let reason = Task.isCancelled ? "cancelled" : "gave up after \(timeout)"
    Issue.record("\(reason) waiting for \(description)", sourceLocation: sourceLocation)
    return false
}

/// Parks callers, deaf to cancellation, until opened: a stand-in for a read or engine call nothing can interrupt.
final class UninterruptibleGate: Sendable {
    let arrivals = Awaitable(0)
    private let state = OSAllocatedUnfairLock(
        initialState: (opened: false, waiters: [CheckedContinuation<Void, Never>]())
    )

    func open() {
        let waiters = state.withLock { state in
            state.opened = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let opened = state.withLock { state in
                if !state.opened { state.waiters.append(continuation) }
                return state.opened
            }
            arrivals.increment()
            if opened { continuation.resume() }
        }
    }
}
