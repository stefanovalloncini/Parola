import Foundation
import ParolaCore

public protocol ClipboardReader: Sendable {
    func currentText() async -> String?
}

struct EmptyClipboardReader: ClipboardReader {
    init() {}
    func currentText() async -> String? { nil }
}

/// Expands trigger phrases into their replacement text. `{{DATE}}`, `{{TIME}}`, `{{ISODATE}}`,
/// `{{CLIPBOARD}}`, `{{APP}}` and `{{SELECTION}}` are filled in per use; `{{CURSOR}}` expands to nothing.
public struct SnippetExpander: TextPostProcessor {
    public let snippets: [Snippet]
    public let clipboard: any ClipboardReader
    /// Only `currentSelection()` is read; a source scoped to the take's app yields nothing from another app. Nil reads nothing.
    public let selectionSource: (any DictationContextSource)?
    public let appName: String?
    public let now: @Sendable () -> Date
    public let selectionTimeout: Duration
    private let clock: any Clock<Duration>
    /// One per snippet, nil where it can't fire: compiled here so an utterance never compiles a trigger.
    private let triggers: [CompiledReplacement?]

    public init(
        snippets: [Snippet],
        clipboard: (any ClipboardReader)? = nil,
        selectionSource: (any DictationContextSource)? = nil,
        appName: String? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        selectionTimeout: Duration = .milliseconds(1500),
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.snippets = snippets
        self.clipboard = clipboard ?? EmptyClipboardReader()
        self.selectionSource = selectionSource
        self.appName = appName
        self.now = now
        self.selectionTimeout = selectionTimeout
        self.clock = clock
        // A whitespace-only trigger compiles to nothing, matching the pane, which shows it as disabled.
        self.triggers = snippets.map { $0.enabled ? $0.triggerRule.compiled() : nil }
    }

    /// The same snippets for one take: `{{APP}}` is the take's app and `{{SELECTION}}` reads from `selectionSource`.
    public func targeting(appName: String?, selectionSource: (any DictationContextSource)? = nil) -> SnippetExpander {
        SnippetExpander(
            snippets: snippets,
            clipboard: clipboard,
            selectionSource: selectionSource ?? self.selectionSource,
            appName: appName,
            now: now,
            selectionTimeout: selectionTimeout,
            clock: clock
        )
    }

    /// Clipboard and selection text go in last, in one pass, so what they hold is neither expanded nor matched by a later trigger.
    public func process(_ text: String) async -> String {
        let timestamp = now()
        var result = text
        for (snippet, trigger) in zip(snippets, triggers) {
            guard let trigger, trigger.hasMatch(in: result) else { continue }
            result = trigger.apply(to: result, replacement: expanded(snippet.replacement, now: timestamp))
        }
        return await fillingReadPlaceholders(in: result)
    }

    private static let clipboardToken = "\u{E000}\u{E002}\u{E001}"
    private static let selectionToken = "\u{E000}\u{E003}\u{E001}"

    private func expanded(_ replacement: String, now: Date) -> String {
        guard replacement.contains("{{") else { return replacement }
        return replacement
            .replacingOccurrences(of: "{{DATE}}", with: Self.longDateFormatter.string(from: now))
            .replacingOccurrences(of: "{{TIME}}", with: Self.shortTimeFormatter.string(from: now))
            .replacingOccurrences(of: "{{ISODATE}}", with: Self.isoDateFormatter.string(from: now))
            .replacingOccurrences(of: "{{APP}}", with: appName ?? "")
            .replacingOccurrences(of: "{{CURSOR}}", with: "")
            .replacingOccurrences(of: "{{CLIPBOARD}}", with: Self.clipboardToken)
            .replacingOccurrences(of: "{{SELECTION}}", with: Self.selectionToken)
    }

    private func fillingReadPlaceholders(in text: String) async -> String {
        let wantsClipboard = text.contains(Self.clipboardToken)
        let wantsSelection = text.contains(Self.selectionToken)
        guard wantsClipboard || wantsSelection else { return text }
        let clipboardText = wantsClipboard ? await clipboard.currentText() ?? "" : ""
        let selectionText = wantsSelection ? await readSelection() : ""
        var out = ""
        var rest = Substring(text)
        while let marker = rest.firstIndex(of: "\u{E000}") {
            out += rest[..<marker]
            let tail = rest[marker...]
            if tail.hasPrefix(Self.clipboardToken) {
                out += clipboardText
                rest = tail.dropFirst(Self.clipboardToken.count)
            } else if tail.hasPrefix(Self.selectionToken) {
                out += selectionText
                rest = tail.dropFirst(Self.selectionToken.count)
            } else {
                out.append(tail.first!)
                rest = tail.dropFirst()
            }
        }
        return out + rest
    }

    private func readSelection() async -> String {
        guard let source = selectionSource else { return "" }
        let read = await AsyncTimeout.run(selectionTimeout, clock: clock) { await source.currentSelection() }
        return (read ?? nil) ?? ""
    }

    private static let longDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .long
        f.timeStyle = .none
        return f
    }()

    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    private static let isoDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}

extension Snippet {
    /// Literal, word-bounded where `_` is a word character, and always case-insensitive.
    var triggerRule: ReplacementRule {
        ReplacementRule(find: trigger, replace: replacement, match: .literalWord, caseSensitive: false)
    }
}
