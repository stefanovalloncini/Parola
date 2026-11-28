import Foundation

/// GCD, not `Task.detached`: a detached job resuming actor work around these NSURL-bridging calls has crashed with EXC_ARM_DA_ALIGN.
func offActorIO<T: Sendable>(
    qos: DispatchQoS.QoSClass = .userInitiated,
    _ work: @escaping @Sendable () -> T
) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: qos).async { continuation.resume(returning: work()) }
    }
}

/// The hop cannot be cancelled once running, so the checks bracket it: one pass of `work`, not eight.
func offActorThrowingIO<T: Sendable>(
    qos: DispatchQoS.QoSClass = .userInitiated,
    _ work: @escaping @Sendable () throws -> T
) async throws -> T {
    try Task.checkCancellation()
    let value: T = try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: qos).async { continuation.resume(with: Result { try work() }) }
    }
    try Task.checkCancellation()
    return value
}
