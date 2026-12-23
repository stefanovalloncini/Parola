import Foundation
import ParolaCore

public protocol ClipboardReader: Sendable {
    func currentText() async -> String?
}

struct EmptyClipboardReader: ClipboardReader {
    init() {}
    func currentText() async -> String? { nil }
}

/// Expands trigger phrases into their replacement text. Each ``SnippetVariable`` is filled in per use; `{{CURSOR}}` expands to nothing.
public struct SnippetExpander: TextPostProcessor {
    public let snippets: [Snippet]
    public let clipboard: any ClipboardReader
    /// Only `currentSelection()` is read; a source scoped to the take's app yields nothing from another app. Nil reads nothing.
    public let selectionSource: (any DictationContextSource)?
    public let appName: String?
    /// The full name of the person dictating. Nil leaves `{{NAME}}` and `{{FIRSTNAME}}` empty.
    public let userName: String?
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
        userName: String? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        selectionTimeout: Duration = .milliseconds(1500),
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.snippets = snippets
        self.clipboard = clipboard ?? EmptyClipboardReader()
        self.selectionSource = selectionSource
        self.appName = appName
        self.userName = userName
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
            userName: userName,
            now: now,
            selectionTimeout: selectionTimeout,
            clock: clock
        )
    }

    /// Triggers match the words said, never the text another snippet puts in.
    public func process(_ text: String) async -> String {
        let marked = await marking(text)
        return marked.filled(marked.text)
    }

    /// `rewrite` gets the words said with a mark in place of each snippet, so what a snippet puts in stays exactly as written.
    public func process(_ text: String, rewriting rewrite: (String) -> String) async -> String {
        let marked = await marking(text)
        return marked.filled(rewrite(marked.text))
    }

    /// The words with a mark in place of each trigger, for a step that may rewrite them before the snippets go in.
    func marking(_ text: String) async -> MarkedSnippets {
        var words = text
        var fired: [String] = []
        for (snippet, trigger) in zip(snippets, triggers) {
            // A private-use character holds the place, since a later trigger such as "1" could match inside a mark.
            guard let trigger, trigger.hasMatch(in: words), let place = Self.place(fired.count) else { continue }
            words = trigger.apply(to: words, replacement: String(place))
            fired.append(snippet.replacement)
        }
        guard !fired.isEmpty else { return MarkedSnippets(text: text) }
        let marks = Array((1...).lazy.map { "{{\($0)}}" }.filter { !text.contains($0) }.prefix(fired.count))
        // By scalar: what follows a trigger, such as an emoji's skin tone, can join its place into one character.
        words = String(String.UnicodeScalarView(words.unicodeScalars.flatMap { scalar in
            marks.indices.first { Self.place($0) == scalar }.map { Array(marks[$0].unicodeScalars) } ?? [scalar]
        }))
        let values = await values(of: fired)
        let texts = fired.map { $0.replacing(Self.token) { values[String($0.output)] ?? String($0.output) } }
        return MarkedSnippets(
            text: words,
            texts: Dictionary(uniqueKeysWithValues: zip(marks, texts)),
            holdsClipboard: values[SnippetVariable.clipboard.token] != nil,
            holdsSelection: values[SnippetVariable.selection.token] != nil
        )
    }

    private static func place(_ index: Int) -> Unicode.Scalar? { Unicode.Scalar(0xF0000 + index) }

    private static var token: Regex<Substring> { /\{\{[A-Z]+\}\}/.matchingSemantics(.unicodeScalar) }

    /// Reads only what the fired snippets use: a clipboard or a selection is not looked at otherwise.
    private func values(of replacements: [String]) async -> [String: String] {
        let timestamp = now()
        var values = ["{{CURSOR}}": ""]
        for variable in SnippetVariable.allCases where replacements.contains(where: { $0.contains(variable.token) }) {
            values[variable.token] = switch variable {
            case .date: Self.longDateFormatter.string(from: timestamp)
            case .time: Self.shortTimeFormatter.string(from: timestamp)
            case .isoDate: Self.isoDateFormatter.string(from: timestamp)
            case .clipboard: await clipboard.currentText() ?? ""
            case .selection: await readSelection()
            case .app: appName ?? ""
            case .name: userName ?? ""
            case .firstName: Self.firstName(of: userName ?? "")
            }
        }
        return values
    }

    private static func firstName(of name: String) -> String {
        PersonNameComponentsFormatter().personNameComponents(from: name)?.givenName
            ?? name.split(separator: " ").first.map(String.init) ?? ""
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

/// A take's words with a mark such as `{{1}}` where each snippet goes, and the text each mark stands for.
struct MarkedSnippets: Sendable {
    let text: String
    var texts: [String: String] = [:]
    var holdsClipboard = false
    var holdsSelection = false

    var isEmpty: Bool { texts.isEmpty }

    private static var mark: Regex<Substring> { /\{\{[0-9]+\}\}/.matchingSemantics(.unicodeScalar) }

    /// `text` with the snippets in place of their marks, exactly as written.
    func filled(_ text: String) -> String {
        isEmpty ? text : text.replacing(Self.mark) { texts[String($0.output)] ?? String($0.output) }
    }

    static func holdsWords(_ text: String) -> Bool {
        text.replacing(mark, with: "").contains { $0.isLetter || $0.isNumber }
    }

    static func holdsLetters(_ text: String) -> Bool {
        text.replacing(mark, with: "").contains(where: \.isLetter)
    }

    /// The same marks around other words.
    func around(_ words: String) -> MarkedSnippets {
        MarkedSnippets(text: words, texts: texts, holdsClipboard: holdsClipboard, holdsSelection: holdsSelection)
    }

    /// A mark for each of `kept` that `text` holds too, so a step that rewrites the text leaves those as they are.
    static func marking(_ kept: [String], in text: String) -> MarkedSnippets {
        var words = text
        var texts: [String: String] = [:]
        // A mark holds digits only, so a word without letters could match inside one.
        for word in kept.sorted(by: { $0.count > $1.count }) where words.contains(word) && word.contains(where: \.isLetter) {
            guard let rule = ReplacementRule(find: word, replace: "", match: .literalWord, caseSensitive: true).compiled(), rule.hasMatch(in: words),
                  let mark = (1...).lazy.map({ "{{\($0)}}" }).first(where: { !words.contains($0) }) else { continue }
            words = rule.apply(to: words, replacement: mark)
            texts[mark] = word
        }
        return MarkedSnippets(text: words, texts: texts)
    }

    /// The words with every mark taken out.
    static func withoutMarks(_ text: String) -> String {
        text.replacing(mark, with: " ")
    }

    /// `text` cut at its marks, in order.
    static func pieces(of text: String) -> [(text: String, isMark: Bool)] {
        var pieces: [(text: String, isMark: Bool)] = []
        var end = text.startIndex
        for match in text.matches(of: mark) {
            if end < match.range.lowerBound { pieces.append((String(text[end..<match.range.lowerBound]), false)) }
            pieces.append((String(match.output), true))
            end = match.range.upperBound
        }
        if end < text.endIndex { pieces.append((String(text[end...]), false)) }
        return pieces
    }

    /// Whether `reply` holds the marks of `sent`: none lost, repeated, made up or bent out of shape, as in `{1}`.
    static func areKept(from sent: String, in reply: String) -> Bool {
        let anyShape = /\{+\s*[0-9]+\s*\}+/.matchingSemantics(.unicodeScalar)
        return sent.matches(of: anyShape).map(\.output).sorted() == reply.matches(of: anyShape).map(\.output).sorted()
    }

    /// Drops the full stop a speech model writes after a snippet said as a sentence of its own, such as a signature or a link.
    static func droppingStops(in text: String) -> String {
        text.replacing(/(\A|[.!?…]\s+|\n\s*)(\{\{[0-9]+\}\})[.!?…]+(?=\s|\z)/) { "\($0.output.1)\($0.output.2)" }
    }

    /// Splits off the snippets said after the last sentence, a signature for one: a clean-up model tends to drop a mark that stands alone there.
    static func splittingEnd(of text: String) -> (body: String, end: String) {
        guard let match = text.firstMatch(of: /(?:([.!?…])\s+|\s*\n\s*)(?:\{\{[0-9]+\}\}[.!?…]*\s*)+\z/) else { return (text, "") }
        let cut = match.output.1?.endIndex ?? match.range.lowerBound
        return (String(text[..<cut]), String(text[cut...]))
    }

    /// Puts the end back after the reply, as a paragraph of its own when the reply has several lines.
    static func joining(_ reply: String, end: String) -> String {
        let ownParagraph = !end.isEmpty && reply.contains("\n") && !end.contains("\n")
        return ownParagraph ? reply + "\n\n" + end.trimmingCharacters(in: .whitespaces) : reply + end
    }

    /// The prompt with a line about marks when `sent` holds one; a model told of marks it wasn't given makes them up.
    static func prompt(_ prompt: Prompt, for sent: String) -> Prompt {
        guard let example = sent.firstMatch(of: mark)?.output else { return prompt }
        var copy = prompt
        copy.instructions += "\n\nCopy every mark like \(example) to your reply exactly as it is, once each: it stands for text that is added later."
        return copy
    }
}

extension Snippet {
    /// Literal, word-bounded where `_` is a word character, and always case-insensitive.
    var triggerRule: ReplacementRule {
        ReplacementRule(find: trigger, replace: replacement, match: .literalWord, caseSensitive: false)
    }
}
