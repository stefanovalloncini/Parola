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
final class DictationPressLatch: Sendable {
    private let edit = OSAllocatedUnfairLock(initialState: false)

    func mark(edit isEdit: Bool) { edit.withLock { $0 = isEdit } }

    func take() -> Bool { edit.withLock { value in defer { value = false }; return value } }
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
