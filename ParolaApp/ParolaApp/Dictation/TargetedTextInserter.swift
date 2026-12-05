import AppKit
import Foundation
import ParolaDictation

struct TargetedTextInserter: TextInserter {
    let base: any TextInserter
    let target: DictationTarget?
    var pasteDelayMs = 0
    var frontmostProcessID: @Sendable () async -> Int32? = {
        await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    }
    var sleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    var pasteboardName: NSPasteboard.Name = .general
    var historyKeepsText = false
    var focusRefusesText: @Sendable (DictationTarget) async -> Bool = {
        await FocusedFieldLocator.focusedElementRefusesText(bundleID: $0.bundleID)
    }
    var send = DictationSend()
    var pressReturn: @Sendable () async -> Void = { await MainActor.run { KeystrokeTextInserter.pressReturn() } }

    func insert(_ text: String) async throws {
        let (body, sends) = send.split(text)
        if pasteDelayMs > 0 { await sleep(.milliseconds(pasteDelayMs)) }
        if body.isEmpty {
            try await verifyTarget(copying: nil)
        } else if var paste = base as? ClipboardPasteInserter {
            paste.beforePaste = { try await verifyTarget(copying: body) }
            try await paste.insert(body)
        } else {
            try await verifyTarget(copying: body)
            try await base.insert(body)
        }
        guard sends else { return }
        await sleep(.milliseconds(80))
        await pressReturn()
    }

    func textAsInserted(_ text: String) -> String {
        send.split(text).text
    }

    private func verifyTarget(copying text: String?) async throws {
        guard let target else { return }
        if let current = await frontmostProcessID(), current != target.processID {
            if let text { await copy(text) }
            throw TextInsertionError.targetChanged
        }
        if await focusRefusesText(target) {
            if let text { await copy(text) }
            throw TextInsertionError.noTextField(inHistory: historyKeepsText)
        }
    }

    private func copy(_ text: String) async {
        await MainActor.run {
            let pasteboard = NSPasteboard(name: pasteboardName)
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
    }
}
