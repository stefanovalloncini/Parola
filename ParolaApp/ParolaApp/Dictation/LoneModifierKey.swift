import AppKit
import ParolaDictation

/// A modifier key that can start dictation on its own. It is stored as the key code with no modifiers.
enum LoneModifierKey: Int, CaseIterable, Sendable {
    case function = 63
    case rightCommand = 54
    case rightOption = 61

    /// Raw flag bits that say which physical ⌘ or ⌥ is down (IOLLEvent.h).
    private enum DeviceBit {
        static let leftCommand: UInt = 0x08
        static let rightCommand: UInt = 0x10
        static let leftOption: UInt = 0x20
        static let rightOption: UInt = 0x40
    }

    init?(keyCode: Int, modifiers: NSEvent.ModifierFlags) {
        guard modifiers.intersection([.command, .option, .control, .shift]).isEmpty,
              let key = LoneModifierKey(rawValue: keyCode) else { return nil }
        self = key
    }

    var displayName: String {
        switch self {
        case .function: String(localized: "Hotkey.Key.Function")
        case .rightCommand: String(localized: "Hotkey.Key.RightCommand")
        case .rightOption: String(localized: "Hotkey.Key.RightOption")
        }
    }

    /// Reads one event for the press rule; nil for events that are none of its business. Mouse events carry no key code, so pass 0.
    /// With `allowsShift`, Shift held beside the key still makes a clean press, and Shift going up or down is no other input.
    func input(type: NSEvent.EventType, keyCode: UInt16, rawFlags: UInt, allowsShift: Bool = false) -> LoneModifierPress.Input? {
        switch type {
        case .flagsChanged:
            guard Int(keyCode) == rawValue else {
                return allowsShift && Self.shiftKeyCodes.contains(Int(keyCode)) ? nil : .otherInput
            }
            guard isDown(rawFlags) else { return .keyUp }
            return isAlone(rawFlags, ignoringShift: allowsShift) ? .cleanKeyDown : .otherInput
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            return .otherInput
        default:
            return nil
        }
    }

    private var ownFlag: NSEvent.ModifierFlags {
        switch self {
        case .function: .function
        case .rightCommand: .command
        case .rightOption: .option
        }
    }

    private var downBit: UInt? {
        switch self {
        case .function: nil
        case .rightCommand: DeviceBit.rightCommand
        case .rightOption: DeviceBit.rightOption
        }
    }

    private var leftTwinBit: UInt? {
        switch self {
        case .function: nil
        case .rightCommand: DeviceBit.leftCommand
        case .rightOption: DeviceBit.leftOption
        }
    }

    private func isDown(_ rawFlags: UInt) -> Bool {
        let flags = NSEvent.ModifierFlags(rawValue: rawFlags)
        guard let downBit, let leftTwinBit else { return flags.contains(ownFlag) }
        if rawFlags & downBit != 0 { return true }
        let reportsDeviceBits = rawFlags & (downBit | leftTwinBit) != 0
        return !reportsDeviceBits && flags.contains(ownFlag)
    }

    private static let shiftKeyCodes: Set<Int> = [56, 60]

    private func isAlone(_ rawFlags: UInt, ignoringShift: Bool) -> Bool {
        var others: NSEvent.ModifierFlags = [.command, .option, .control, .shift, .function]
        others.remove(ownFlag)
        if ignoringShift { others.remove(.shift) }
        guard NSEvent.ModifierFlags(rawValue: rawFlags).isDisjoint(with: others) else { return false }
        guard let leftTwinBit else { return true }
        return rawFlags & leftTwinBit == 0
    }
}
