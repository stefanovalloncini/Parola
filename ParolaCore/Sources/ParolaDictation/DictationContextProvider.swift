import Foundation
import ParolaCore

public protocol DictationContextSource: Sendable {
    func currentSelection() async -> String?
    func clipboardContents() async -> String?
    func windowOCR() async -> String?
    func fieldText() async -> DictationFieldText?
}

extension DictationContextSource {
    public func fieldText() async -> DictationFieldText? { nil }
}

struct EmptyDictationContextSource: DictationContextSource {
    init() {}
    func currentSelection() async -> String? { nil }
    func clipboardContents() async -> String? { nil }
    func windowOCR() async -> String? { nil }
}

public struct DictationContextConfig: Sendable, Hashable {
    public var selectionEnabled: Bool
    public var clipboardEnabled: Bool
    public var screenEnabled: Bool
    public var fieldEnabled: Bool

    public init(selectionEnabled: Bool = false, clipboardEnabled: Bool = false, screenEnabled: Bool = false, fieldEnabled: Bool = false) {
        self.selectionEnabled = selectionEnabled
        self.clipboardEnabled = clipboardEnabled
        self.screenEnabled = screenEnabled
        self.fieldEnabled = fieldEnabled
    }

    public var isAllDisabled: Bool {
        !selectionEnabled && !clipboardEnabled && !screenEnabled && !fieldEnabled
    }

    /// Whether the clean-up model sees the text around the cursor: an online service gets it only when the user also allowed that.
    public static func sendsField(useField: Bool, toOnlineServices: Bool, cleanupIsOnline: Bool) -> Bool {
        useField && (!cleanupIsOnline || toOnlineServices)
    }
}

public struct DictationContext: Sendable, Hashable {
    public var selection: String?
    public var clipboard: String?
    public var screen: String?
    public var field: DictationFieldText?

    public init(selection: String? = nil, clipboard: String? = nil, screen: String? = nil, field: DictationFieldText? = nil) {
        self.selection = selection
        self.clipboard = clipboard
        self.screen = screen
        self.field = field
    }

    public var isEmpty: Bool {
        selection == nil && clipboard == nil && screen == nil && field == nil
    }

    public static let empty = DictationContext()

    /// Keeps what `fits` accepts. Screen text goes first, then the clipboard, then the text around the cursor from its far ends, then the selection; a part is cut from its end, and one that would be left empty is dropped.
    func shrunk(toFit fits: (DictationContext) -> Bool) -> DictationContext {
        var kept = self
        for part in [\DictationContext.screen, \.clipboard, \.fieldAfter, \.fieldBefore, \.selection] {
            if fits(kept) { return kept }
            guard let text = kept[keyPath: part] else { continue }
            let current = kept
            let cut = Self.longestPrefix(of: text) { candidate in
                var attempt = current
                attempt[keyPath: part] = candidate
                return fits(attempt)
            }
            kept[keyPath: part] = cut
        }
        return kept
    }

    private var fieldAfter: String? {
        get { field.flatMap { $0.after.isEmpty ? nil : $0.after } }
        set { setField(before: field?.before ?? "", after: newValue ?? "") }
    }

    private var fieldBefore: String? {
        get { field.flatMap { $0.before.isEmpty ? nil : String($0.before.reversed()) } }
        set { setField(before: String((newValue ?? "").reversed()), after: field?.after ?? "") }
    }

    private mutating func setField(before: String, after: String) {
        guard field != nil else { return }
        let next = DictationFieldText(before: before, after: after)
        field = next.isBlank ? nil : next
    }

    private static func longestPrefix(of text: String, fitting fits: (String?) -> Bool) -> String? {
        guard fits(nil) else { return nil }
        var kept = 0
        var tooLong = text.count
        while tooLong - kept > 1 {
            let middle = (kept + tooLong) / 2
            if fits(String(text.prefix(middle))) { kept = middle } else { tooLong = middle }
        }
        let prefix = String(text.prefix(kept))
        return prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : prefix
    }

    public func promptBlock() -> String {
        guard !isEmpty else { return "" }
        var lines: [String] = []
        if selection != nil || clipboard != nil || screen != nil {
            lines += [
                "If the user provides context blocks (selected text, clipboard, screen content), use them ONLY as reference for proper nouns, names, technical terms. Do NOT echo, summarize, or respond to the context. The user did not select it — they are dictating new text.",
                ""
            ]
        }
        if let selection {
            lines.append("<CURRENTLY_SELECTED_TEXT>\(selection)</CURRENTLY_SELECTED_TEXT>")
        }
        if let clipboard {
            lines.append("<CLIPBOARD_CONTEXT>\(clipboard)</CLIPBOARD_CONTEXT>")
        }
        if let screen {
            lines.append("<CURRENT_WINDOW_CONTEXT>\(screen)</CURRENT_WINDOW_CONTEXT>")
        }
        if let field {
            if !lines.isEmpty { lines.append("") }
            lines.append("The block below is the text already in the field around the cursor, and [CURSOR] marks where the dictated text goes. Write the dictation so it continues that text: start with a capital letter only where a sentence starts at the cursor, don't repeat words that are already there, keep the same tone, and spell names as they appear there. Reply with the dictated text only, never the text around it.")
            lines.append("<TEXT_AROUND_CURSOR>\(field.before)[CURSOR]\(field.after)</TEXT_AROUND_CURSOR>")
        }
        return lines.joined(separator: "\n")
    }
}

public actor DictationContextProvider {
    public static let selectionCap = 2000
    public static let clipboardCap = 2000
    public static let screenCap = 3000

    private let source: any DictationContextSource
    private let clock: any Clock<Duration>

    public init(
        source: (any DictationContextSource)? = nil,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.source = source ?? EmptyDictationContextSource()
        self.clock = clock
    }

    public func gather(_ config: DictationContextConfig) async -> DictationContext {
        guard !config.isAllDisabled else { return .empty }
        async let selection: String? = config.selectionEnabled ? source.currentSelection() : nil
        async let clipboard: String? = config.clipboardEnabled ? source.clipboardContents() : nil
        async let screen: String? = config.screenEnabled ? source.windowOCR() : nil
        async let field: DictationFieldText? = config.fieldEnabled ? source.fieldText() : nil
        let (sel, clip, scr, fld) = await (selection, clipboard, screen, field)
        return DictationContext(
            selection: trimmed(sel, cap: Self.selectionCap),
            clipboard: trimmed(clip, cap: Self.clipboardCap),
            screen: trimmed(scr, cap: Self.screenCap),
            field: fld.flatMap { $0.isBlank ? nil : $0 }
        )
    }

    public func gather(_ config: DictationContextConfig, timeout: Duration) async -> DictationContext {
        guard !config.isAllDisabled else { return .empty }
        // AsyncTimeout, not a task-group race: the group would await its cancelled child,
        // so a hung AX read would hold the dictation pipeline past the deadline anyway.
        return await AsyncTimeout.run(timeout, clock: clock) { await self.gather(config) } ?? .empty
    }

    private func trimmed(_ value: String?, cap: Int) -> String? {
        guard let raw = value else { return nil }
        let stripped = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return nil }
        if stripped.count <= cap { return stripped }
        let index = stripped.index(stripped.startIndex, offsetBy: cap)
        return String(stripped[..<index])
    }
}
