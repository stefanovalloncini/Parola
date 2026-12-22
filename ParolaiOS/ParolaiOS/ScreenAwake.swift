import UIKit

/// iOS suspends the app soon after the screen locks, which cuts a download off, so the screen stays on for one.
@MainActor
enum ScreenAwake {
    private static var holds = 0 {
        didSet { UIApplication.shared.isIdleTimerDisabled = holds > 0 }
    }

    static func during<Value: Sendable>(_ work: @MainActor () async throws -> Value) async rethrows -> Value {
        holds += 1
        defer { holds -= 1 }
        return try await work()
    }
}
