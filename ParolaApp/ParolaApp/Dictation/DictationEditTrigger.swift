import AppKit
import Foundation
import os
import ParolaDictation

/// Shift added to the dictation trigger starts an edit by voice instead of a dictation.
enum DictationEditTrigger {
    /// Shift can't mark an edit when the dictation shortcut already holds it.
    static func shiftEdits(dictationModifiers: NSEvent.ModifierFlags) -> Bool {
        !dictationModifiers.contains(.shift)
    }

    static func isEdit(dictationModifiers: NSEvent.ModifierFlags, shiftHeld: Bool) -> Bool {
        shiftHeld && shiftEdits(dictationModifiers: dictationModifiers)
    }

    /// The combination that starts an edit from the keyboard shortcut; nil for a lone modifier key or a shortcut that holds Shift.
    static func shiftedCombination(keyCode: Int, modifiers: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags? {
        guard shiftEdits(dictationModifiers: modifiers), LoneModifierKey(keyCode: keyCode, modifiers: modifiers) == nil else { return nil }
        return modifiers.intersection([.command, .control, .option, .shift]).union(.shift)
    }

    /// The Edit by Voice key has no shortcut until one is recorded.
    static let noKey = -1

    static func shiftIsDown() -> Bool {
        CGEventSource.flagsState(.combinedSessionState).contains(.maskShift)
    }
}

/// Whether the latest press of a dictation trigger asked for an edit; the press's configuration takes it once.
/// A mark left by a press that started nothing, as a toggle's stop press, goes stale after `freshFor`.
final class DictationPressLatch: Sendable {
    static let freshFor: Duration = .milliseconds(1500)

    private let edit = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
    private let now: @Sendable () -> ContinuousClock.Instant

    init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    func mark(edit isEdit: Bool) {
        let at = now()
        edit.withLock { $0 = isEdit ? at : nil }
    }

    func take() -> Bool {
        let at = now()
        return edit.withLock { markedAt in
            defer { markedAt = nil }
            guard let markedAt else { return false }
            return markedAt.duration(to: at) <= Self.freshFor
        }
    }
}

/// Notes on the latch whether each press of `base` is an edit, before the press goes on.
final class EditMarkingHotkeyMonitor: HotkeyMonitor {
    let base: any HotkeyMonitor
    private let latch: DictationPressLatch
    private let isEdit: @Sendable () -> Bool

    init(_ base: any HotkeyMonitor, latch: DictationPressLatch, isEdit: @escaping @Sendable () -> Bool) {
        self.base = base
        self.latch = latch
        self.isEdit = isEdit
    }

    func start(handler: @escaping @Sendable (HotkeyEvent) -> Void) async {
        await startTimed { event, _ in handler(event) }
    }

    func startTimed(_ handler: @escaping @Sendable (HotkeyEvent, Date) -> Void) async {
        let latch = latch, isEdit = isEdit
        await base.startTimed { event, at in
            if case .press = event { latch.mark(edit: isEdit()) }
            handler(event, at)
        }
    }

    func stop() async {
        await base.stop()
    }
}
