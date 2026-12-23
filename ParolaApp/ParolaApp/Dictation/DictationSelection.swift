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
    /// Neither Accessibility nor ⌘C could say what is selected.
    case unreadable
}

/// Copies the selection with ⌘C and puts back what the clipboard held before.
struct SelectionCopier: Sendable {
    var pasteboardName: NSPasteboard.Name = .general
    var postCopy: @MainActor @Sendable () -> Void = { SelectionCopier.postCmdC() }
    var wait: Duration = .milliseconds(400)
    /// A copy that lands after `wait` is still undone, for this long.
    var lateWatch: Duration = .seconds(1)
    var modifierWait: Duration = .milliseconds(500)
    var modifiersDown: @Sendable () -> Bool = {
        !CGEventSource.flagsState(.combinedSessionState).intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
    }
    var isFrontmost: @MainActor @Sendable (Int32?) -> Bool = { processID in
        processID.map { NSWorkspace.shared.frontmostApplication?.processIdentifier == $0 } ?? true
    }
    /// Whether what ⌘C copied counts as a selection.
    var isSelection: @MainActor @Sendable (NSPasteboard) -> Bool = { _ in true }
    /// Seconds since the person last pressed a key or clicked, by the keyboard and mouse and not by events an app posts.
    var sinceInput: @Sendable () -> TimeInterval = {
        let inputs: [CGEventType] = [.keyDown, .leftMouseDown, .leftMouseUp, .rightMouseUp]
        return inputs.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
    }

    /// The copied text; nil when the copy couldn't be made or read, as when a key is still held, another app is in front, or nothing came within `wait`.
    func copySelection(from processID: Int32? = nil) async -> String? {
        let name = pasteboardName
        let modifiersFree = ContinuousClock.now + modifierWait
        while modifiersDown() {
            guard ContinuousClock.now < modifiersFree, !Task.isCancelled else { return nil }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard !Task.isCancelled, await isFrontmost(processID) else { return nil }
        let pending = await MainActor.run { PendingPasteRestores.takeReusablePrior(on: name) }
        let prior: PasteboardSnapshot
        if let pending {
            prior = pending
        } else {
            prior = await PasteboardSnapshot.capture(named: name)
        }
        let before = await MainActor.run { () -> Int in
            let count = NSPasteboard(name: name).changeCount
            postCopy()
            return count
        }
        let posted = ContinuousClock.now
        if let copied = await Self.change(on: name, from: before, for: wait) {
            return await MainActor.run {
                let pasteboard = NSPasteboard(name: name)
                // Something newer than the ⌘C is neither the selection nor ours to undo.
                guard pasteboard.changeCount == copied else { return nil }
                // A password manager answers ⌘C with the password of the item picked in its list.
                let text = PasteboardSnapshot.isMarkedPrivate(pasteboard) || !isSelection(pasteboard) ? nil : pasteboard.string(forType: .string)
                prior.restore(to: pasteboard)
                return text.flatMap { $0.isEmpty ? nil : $0 }
            }
        }
        let baseline = await MainActor.run { () -> Int in
            let pasteboard = NSPasteboard(name: name)
            guard pending != nil, pasteboard.changeCount == before else { return before }
            prior.restore(to: pasteboard)
            return pasteboard.changeCount
        }
        let late = lateWatch, sinceInput = sinceInput
        Task {
            guard let copied = await Self.change(on: name, from: baseline, for: late, stopsOnCancel: false) else { return }
            // After a key or a click it may be the person's own copy, which stays.
            guard sinceInput() >= posted.duration(to: .now) / .seconds(1) - 0.05 else { return }
            await MainActor.run {
                let pasteboard = NSPasteboard(name: name)
                if pasteboard.changeCount == copied { prior.restore(to: pasteboard) }
            }
        }
        return nil
    }

    /// The clipboard's count once it has changed and held still for a tick, as some apps write in steps; nil when nothing came within `span`.
    private static func change(on name: NSPasteboard.Name, from count: Int, for span: Duration, stopsOnCancel: Bool = true) async -> Int? {
        let deadline = ContinuousClock.now + span
        var seen = count
        while true {
            let now = await MainActor.run { NSPasteboard(name: name).changeCount }
            if now != count, now == seen { return now }
            if now == count, ContinuousClock.now >= deadline || (stopsOnCancel && Task.isCancelled) { return nil }
            seen = now
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// With nothing selected, the Finder copies a file and many code editors the whole line with its line break.
    @MainActor
    static func looksSelected(_ pasteboard: NSPasteboard) -> Bool {
        if pasteboard.availableType(from: [.fileURL]) != nil { return false }
        guard let text = pasteboard.string(forType: .string), text.last?.isNewline == true else { return true }
        return text.dropLast().contains(where: \.isNewline)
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
    var targetProcessID: Int32?
    var accessibility: @Sendable () async -> AXSelection
    var copier = SelectionCopier()

    init(targetProcessID: Int32?) {
        self.targetProcessID = targetProcessID
        let source = MacContextSource(targetProcessID: targetProcessID)
        accessibility = { await source.editSelection() }
    }

    init(targetProcessID: Int32? = nil, accessibility: @escaping @Sendable () async -> AXSelection, copier: SelectionCopier) {
        self.targetProcessID = targetProcessID
        self.accessibility = accessibility
        self.copier = copier
    }

    /// A question does without a selection, so ⌘C counts only when it looks like one. Parola is never sent ⌘C, which there can copy a whole transcript.
    static func forQuestion(in processID: Int32) -> EditSelectionReader {
        var reader = EditSelectionReader(targetProcessID: processID)
        reader.copier.isSelection = { SelectionCopier.looksSelected($0) }
        if processID == ProcessInfo.processInfo.processIdentifier { reader.copier.isFrontmost = { _ in false } }
        return reader
    }

    func read() async -> EditSelection {
        switch await accessibility() {
        case .text(let text): return .text(text)
        case .none: return .none
        case .secure: return .secure
        case .unknown:
            guard let copied = await copier.copySelection(from: targetProcessID) else { return .unreadable }
            return .text(copied)
        }
    }
}
