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
    /// Only `currentSelection()` is read; a source scoped to the take's app yields nothing from another app.
    public let selectionSource: any DictationContextSource
    public let appName: String?
    public let now: @Sendable () -> Date
    /// One per snippet, nil where it can't fire: compiled here so an utterance never compiles a trigger.
    private let triggers: [CompiledReplacement?]

    public init(
        snippets: [Snippet],
        clipboard: (any ClipboardReader)? = nil,
        selectionSource: (any DictationContextSource)? = nil,
        appName: String? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.snippets = snippets
        self.clipboard = clipboard ?? EmptyClipboardReader()
        self.selectionSource = selectionSource ?? EmptyDictationContextSource()
        self.appName = appName
        self.now = now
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
            now: now
        )
    }

    public func process(_ text: String) async -> String {
        let timestamp = now()
        var result = text
        for (snippet, trigger) in zip(snippets, triggers) {
            guard let trigger, trigger.hasMatch(in: result) else { continue }
            let expanded = await expand(snippet.replacement, now: timestamp)
            result = trigger.apply(to: result, replacement: expanded)
        }
        return result
    }

    func expand(_ replacement: String, now: Date) async -> String {
        guard replacement.contains("{{") else { return replacement }
        var out = replacement
        out = out.replacingOccurrences(of: "{{DATE}}", with: Self.longDateFormatter.string(from: now))
        out = out.replacingOccurrences(of: "{{TIME}}", with: Self.shortTimeFormatter.string(from: now))
        out = out.replacingOccurrences(of: "{{ISODATE}}", with: Self.isoDateFormatter.string(from: now))
        out = out.replacingOccurrences(of: "{{APP}}", with: appName ?? "")
        out = out.replacingOccurrences(of: "{{CURSOR}}", with: "")
        if out.contains("{{CLIPBOARD}}") {
            out = out.replacingOccurrences(of: "{{CLIPBOARD}}", with: await clipboard.currentText() ?? "")
        }
        if out.contains("{{SELECTION}}") {
            out = out.replacingOccurrences(of: "{{SELECTION}}", with: await selectionSource.currentSelection() ?? "")
        }
        return out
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
