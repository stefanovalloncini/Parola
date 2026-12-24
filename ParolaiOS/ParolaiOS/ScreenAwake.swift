import SwiftUI
import UIKit

/// iOS suspends the app soon after the screen locks, which ends what only runs while Parola is open, so the screen stays on for it.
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

    fileprivate static func hold(_ isHeld: Bool) { holds += isHeld ? 1 : -1 }
}

private struct KeepsScreenAwake: ViewModifier {
    let isActive: Bool
    @State private var isHeld = false

    func body(content: Content) -> some View {
        content
            .onAppear { hold(isActive) }
            .onChange(of: isActive) { _, active in hold(active) }
            .onDisappear { hold(false) }
    }

    private func hold(_ wanted: Bool) {
        guard wanted != isHeld else { return }
        isHeld = wanted
        ScreenAwake.hold(wanted)
    }
}

extension View {
    /// Keeps the screen on while this is shown and `isActive`.
    func keepsScreenAwake(_ isActive: Bool) -> some View {
        modifier(KeepsScreenAwake(isActive: isActive))
    }
}
