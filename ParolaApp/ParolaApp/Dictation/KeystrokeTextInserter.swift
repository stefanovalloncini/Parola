import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import ParolaCore
import ParolaDictation

struct KeystrokeTextInserter: TextInserter {
    var trustCheck: @Sendable () -> Bool = { AXIsProcessTrusted() }
    var pasteboardName: NSPasteboard.Name = .general
    /// A typed line break is Return, and in a terminal Return runs the line.
    var flattensLineBreaks = false

    private static let paceBatchSize = 8

    /// Splits only between scalars: a surrogate pair posted across two events arrives
    /// as an unpaired surrogate and renders as U+FFFD in the target app.
    nonisolated static func utf16Batches(of text: String, maxUnits: Int) -> [[UInt16]] {
        var batches: [[UInt16]] = []
        var current: [UInt16] = []
        for scalar in text.unicodeScalars {
            let units = Array(String(scalar).utf16)
            if !current.isEmpty, current.count + units.count > maxUnits {
                batches.append(current)
                current = []
            }
            current.append(contentsOf: units)
        }
        if !current.isEmpty {
            batches.append(current)
        }
        return batches
    }

    nonisolated static func typedText(_ text: String, flattensLineBreaks: Bool) -> String {
        guard flattensLineBreaks else { return text }
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    func insert(_ text: String) async throws {
        guard trustCheck() else {
            ParolaLog.notice(.appPermissions, "keystroke insertion blocked: accessibility not granted")
            await MainActor.run {
                let pasteboard = NSPasteboard(name: pasteboardName)
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            }
            throw TextInsertionError.accessibilityDenied
        }
        let batches = Self.utf16Batches(of: Self.typedText(text, flattensLineBreaks: flattensLineBreaks), maxUnits: Self.paceBatchSize)
        for (index, batch) in batches.enumerated() {
            await MainActor.run { postKeystrokes(batch) }
            if index < batches.count - 1 {
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
    }

    @MainActor
    private func postKeystrokes(_ units: [UInt16]) {
        guard !units.isEmpty else { return }
        let (down, up) = Self.events(for: units)
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    @MainActor
    static func pressReturn() {
        let source = CGEventSource(stateID: .combinedSessionState)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Return), keyDown: keyDown)
            event?.flags = []
            SyntheticKeyEvent.mark(event)
            event?.post(tap: .cghidEventTap)
        }
    }

    nonisolated static func events(for units: [UInt16]) -> (down: CGEvent?, up: CGEvent?) {
        let source = CGEventSource(stateID: .combinedSessionState)
        var buffer = units
        let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
        down?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: &buffer)
        // Events inherit the live modifier state: a still-held hotkey modifier would turn
        // an inserted "w" into ⌘W in the target app.
        down?.flags = []
        let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
        up?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: &buffer)
        up?.flags = []
        SyntheticKeyEvent.mark(down)
        SyntheticKeyEvent.mark(up)
        return (down, up)
    }
}
