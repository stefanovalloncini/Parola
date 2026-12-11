import Foundation

enum OffMain {
    /// Continuation + GCD, not Task.detached: a detached job resuming a main-actor task
    /// around NSURL-bridging Foundation calls has crashed with EXC_ARM_DA_ALIGN before
    /// (same class as the watched-folder bookmark and duration-probe fixes).
    nonisolated static func io<T: Sendable>(
        qos: DispatchQoS.QoSClass = .userInitiated,
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: qos).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}
