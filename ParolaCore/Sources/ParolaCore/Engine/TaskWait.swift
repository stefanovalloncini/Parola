import os

extension Task where Failure == any Error {
    /// The task's result, or `CancellationError` as soon as the caller is cancelled. The task itself goes on.
    public func valueUnlessCancelled() async throws -> Success {
        let pending = OSAllocatedUnfairLock<CheckedContinuation<Success, any Error>?>(initialState: nil)
        @Sendable func take() -> CheckedContinuation<Success, any Error>? {
            pending.withLock { held in
                defer { held = nil }
                return held
            }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending.withLock { $0 = continuation }
                // Checked after the store: a cancel that came before it found nothing to resume.
                if _Concurrency.Task<Never, Never>.isCancelled {
                    take()?.resume(throwing: _Concurrency.CancellationError())
                    return
                }
                _Concurrency.Task<Void, Never> {
                    let result = await self.result
                    take()?.resume(with: result)
                }
            }
        } onCancel: {
            take()?.resume(throwing: _Concurrency.CancellationError())
        }
    }
}
