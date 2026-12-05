import AppKit
import Carbon.HIToolbox
import Foundation

/// What Accessibility says the focused field has selected.
enum AXSelection: Equatable, Sendable {
    case text(String)
    case none
    /// A password field or secure keyboard entry: nothing may be read.
    case secure
    /// Accessibility couldn't tell, as in apps that don't expose their text.
    case unknown
}

/// The selection an edit works on.
enum EditSelection: Equatable, Sendable {
    case text(String)
    case none
    case secure
}

/// Copies the selection with ⌘C and puts back what the clipboard held before.
struct SelectionCopier: Sendable {
    var pasteboardName: NSPasteboard.Name = .general
    var postCopy: @MainActor @Sendable () -> Void = { SelectionCopier.postCmdC() }
    var wait: Duration = .milliseconds(400)

    func copySelection() async -> String? {
        let name = pasteboardName
        let prior = await PasteboardSnapshot.capture(named: name)
        let before = await MainActor.run { () -> Int in
            let count = NSPasteboard(name: name).changeCount
            postCopy()
            return count
        }
        let deadline = ContinuousClock.now + wait
        var copied = await MainActor.run { NSPasteboard(name: name).changeCount != before }
        while !copied, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
            copied = await MainActor.run { NSPasteboard(name: name).changeCount != before }
        }
        guard copied else { return nil }
        return await MainActor.run {
            let pasteboard = NSPasteboard(name: name)
            let text = pasteboard.string(forType: .string)
            prior.restore(to: pasteboard)
            return text
        }
    }

    @MainActor
    static func postCmdC() {
        let source = CGEventSource(stateID: .combinedSessionState)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: keyDown)
            event?.flags = .maskCommand
            SyntheticKeyEvent.mark(event)
            event?.post(tap: .cghidEventTap)
        }
    }
}

/// Reads the selection over Accessibility, and with ⌘C only when Accessibility can't tell.
struct EditSelectionReader: Sendable {
    var accessibility: @Sendable () async -> AXSelection
    var copier = SelectionCopier()

    init(targetProcessID: Int32?) {
        let source = MacContextSource(targetProcessID: targetProcessID)
        accessibility = { await source.editSelection() }
    }

    init(accessibility: @escaping @Sendable () async -> AXSelection, copier: SelectionCopier) {
        self.accessibility = accessibility
        self.copier = copier
    }

    func read() async -> EditSelection {
        switch await accessibility() {
        case .text(let text): return .text(text)
        case .none: return .none
        case .secure: return .secure
        case .unknown:
            guard let copied = await copier.copySelection(), !copied.isEmpty else { return .none }
            return .text(copied)
        }
    }
}
