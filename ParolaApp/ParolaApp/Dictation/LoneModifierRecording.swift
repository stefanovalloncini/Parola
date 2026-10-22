import AppKit
import Carbon.HIToolbox

/// Follows the modifier keys while a shortcut is recorded. A modifier that goes down and up with nothing in between is a lone key; a key-down in between makes it a combination.
struct LoneModifierRecording {
    enum Outcome: Equatable {
        case record(LoneModifierKey)
        case reject
    }

    private static let tracked: NSEvent.ModifierFlags = [.command, .option, .control, .shift, .function]

    private var held: NSEvent.ModifierFlags
    private var candidate: UInt16?

    init(held: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        self.held = held.intersection(Self.tracked)
    }

    mutating func flagsChanged(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Outcome? {
        let now = flags.intersection(Self.tracked)
        defer { held = now }
        if Int(keyCode) == kVK_CapsLock {
            return held.isEmpty && now.isEmpty ? .reject : nil
        }
        guard now.isEmpty else {
            candidate = held.isEmpty ? keyCode : nil
            return nil
        }
        defer { candidate = nil }
        guard let code = candidate else { return nil }
        return LoneModifierKey(rawValue: Int(code)).map(Outcome.record) ?? .reject
    }

    mutating func keyDown() {
        candidate = nil
    }
}
