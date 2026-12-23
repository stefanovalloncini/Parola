import AppKit
import Foundation
import os
import ParolaCore
import ParolaDictation

/// What a press of a dictation trigger starts.
enum DictationPress: Sendable {
    case dictation
    case edit
    case question
    case translation
}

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

    /// The Edit by Voice, Ask by Voice and Dictate and Translate keys have no shortcut until one is recorded.
    static let noKey = -1

    /// The Ask by Voice key as dictation listens for it: none while AI is switched off by policy, as nothing could answer.
    static func questionKey(_ keyCode: Int, features: FeatureSet) -> Int {
        features.isEnabled(.ai) ? keyCode : noKey
    }

    static func shiftIsDown() -> Bool {
        CGEventSource.flagsState(.combinedSessionState).contains(.maskShift)
    }
}

/// What the latest press of a dictation trigger asked for, unless a dictation; the press's configuration takes it once.
/// A mark left by a press that started nothing, as a toggle's stop press, goes stale after `freshFor`.
final class DictationPressLatch: Sendable {
    static let freshFor: Duration = .milliseconds(1500)

    private let marked = OSAllocatedUnfairLock<(press: DictationPress, at: ContinuousClock.Instant)?>(initialState: nil)
    private let now: @Sendable () -> ContinuousClock.Instant

    init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    func mark(_ press: DictationPress) {
        let at = now()
        marked.withLock { $0 = (press, at) }
    }

    func take() -> DictationPress {
        let at = now()
        return marked.withLock { mark in
            defer { mark = nil }
            guard let mark, mark.at.duration(to: at) <= Self.freshFor else { return .dictation }
            return mark.press
        }
    }
}

/// Notes on the latch what each press of `base` starts, before the press goes on.
final class PressMarkingHotkeyMonitor: HotkeyMonitor {
    let base: any HotkeyMonitor
    private let latch: DictationPressLatch
    private let press: @Sendable () -> DictationPress

    init(_ base: any HotkeyMonitor, latch: DictationPressLatch, press: @escaping @Sendable () -> DictationPress) {
        self.base = base
        self.latch = latch
        self.press = press
    }

    func start(handler: @escaping @Sendable (HotkeyEvent) -> Void) async {
        await startTimed { event, _ in handler(event) }
    }

    func startTimed(_ handler: @escaping @Sendable (HotkeyEvent, Date) -> Void) async {
        let latch = latch, press = press
        await base.startTimed { event, at in
            if case .press = event { latch.mark(press()) }
            handler(event, at)
        }
    }

    func stop() async {
        await base.stop()
    }
}
