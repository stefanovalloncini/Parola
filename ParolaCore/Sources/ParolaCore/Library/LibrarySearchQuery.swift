import Foundation

/// What a person typed in a library search. Plain words must all appear; each quoted phrase has to appear whole; `key:value` tokens narrow or scope the search.
public struct LibrarySearchQuery: Sendable, Equatable {
    /// A `key:value` word the parser recognised. Names are English only; the values of `person`, `folder` and `label` are the person's own.
    public struct Token: Sendable, Equatable, Hashable {
        public enum Kind: String, Sendable, CaseIterable {
            case scope = "in"
            case person, folder, label, after, before, lang
        }

        public let kind: Kind
        public let value: String

        public init(kind: Kind, value: String) {
            self.kind = kind
            self.value = value
        }

        /// The token as it is typed: a value with spaces is quoted.
        public var text: String {
            let clean = value.filter { !LibrarySearchQuery.quotes.contains($0) }
            let needsQuotes = clean.contains(where: \.isWhitespace)
            return "\(kind.rawValue):" + (needsQuotes ? "\"\(clean)\"" : clean)
        }
    }

    public enum Scope: String, Sendable, Equatable {
        case transcripts, titles
    }

    /// The text outside quotes and tokens, as one string.
    public let plain: String
    /// Each quoted phrase with its inner spacing collapsed; empty pairs are dropped.
    public let phrases: [String]
    /// The recognised tokens, in the order they were typed.
    public let tokens: [Token]
    /// The start of the first day `after:` allows; the latest one when several are given.
    public let from: Date?
    /// The start of the day after the last day `before:` allows (so `from <= date < until`); the earliest one when several are given.
    public let until: Date?

    fileprivate static let quotes: Set<Character> = ["\"", "\u{201C}", "\u{201D}", "\u{201E}", "\u{00AB}", "\u{00BB}"]

    /// Any quote character opens or closes a phrase, so a smart-quote field and a straight one read the same; an unclosed one runs to the end.
    /// `now` and `calendar` resolve relative dates such as `7d`.
    public init(_ text: String, now: Date = Date(), calendar: Calendar = .current) {
        var words: [String] = []
        var phrases: [String] = []
        var tokens: [Token] = []
        var from: Date?
        var until: Date?
        var current = ""
        var insideQuotes = false
        var quotedKind: Token.Kind?

        func accept(_ kind: Token.Kind, _ raw: String) -> Bool {
            guard let value = Self.normalizedValue(raw, for: kind) else { return false }
            switch kind {
            case .after:
                guard let day = Self.day(value, now: now, calendar: calendar) else { return false }
                from = max(from ?? day, day)
            case .before:
                guard let day = Self.day(value, now: now, calendar: calendar),
                      let next = calendar.date(byAdding: .day, value: 1, to: day) else { return false }
                until = min(until ?? next, next)
            default:
                break
            }
            let token = Token(kind: kind, value: value)
            if !tokens.contains(token) { tokens.append(token) }
            return true
        }

        func flushOutside() {
            for word in current.split(whereSeparator: \.isWhitespace) {
                let word = String(word)
                if let colon = word.firstIndex(of: ":"),
                   let kind = Token.Kind(rawValue: word[..<colon].lowercased()),
                   accept(kind, String(word[word.index(after: colon)...])) {
                    continue
                }
                words.append(word)
            }
            current = ""
        }

        func closeQuotes() {
            let value = current.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if let kind = quotedKind {
                if !accept(kind, value) {
                    words.append(kind.rawValue + ":")
                    words.append(contentsOf: value.split(separator: " ").map(String.init))
                }
            } else if !value.isEmpty {
                phrases.append(value)
            }
            current = ""
            quotedKind = nil
        }

        for character in text {
            guard Self.quotes.contains(character) else {
                current.append(character)
                continue
            }
            if insideQuotes {
                closeQuotes()
            } else {
                let trailing = current.split(whereSeparator: \.isWhitespace).last.map(String.init)
                if let trailing, current.last?.isWhitespace == false, trailing.hasSuffix(":"),
                   let kind = Token.Kind(rawValue: trailing.dropLast().lowercased()) {
                    current.removeLast(trailing.count)
                    quotedKind = kind
                }
                flushOutside()
            }
            insideQuotes.toggle()
        }
        if insideQuotes { closeQuotes() } else { flushOutside() }

        self.plain = words.joined(separator: " ")
        self.phrases = phrases
        self.tokens = tokens
        self.from = from
        self.until = until
    }

    /// What Find in the transcript should look for: the first phrase when there is one, else the words as typed.
    public var findText: String {
        phrases.first ?? plain.trimmingCharacters(in: .whitespaces)
    }

    /// The plain words and phrases as one string, for matching names against.
    public var freeText: String {
        ([plain] + phrases).filter { !$0.isEmpty }.joined(separator: " ")
    }

    public var hasText: Bool { !plain.isEmpty || !phrases.isEmpty }

    /// Whether any token narrows the set of recordings; `in:` only scopes the text.
    public var hasEntryFilters: Bool { tokens.contains { $0.kind != .scope } }

    /// nil when the text may match anywhere, which is also what asking for both `in:` values means.
    public var scope: Scope? {
        let scopes = Set(values(of: .scope))
        guard scopes.count == 1, let only = scopes.first else { return nil }
        return Scope(rawValue: only)
    }

    public func values(of kind: Token.Kind) -> [String] {
        tokens.filter { $0.kind == kind }.map(\.value)
    }

    /// The tokens, then the text, as one string to put back in a search field.
    public static func compose(_ tokens: [Token], text: String) -> String {
        (tokens.map(\.text) + [text.trimmingCharacters(in: .whitespaces)]).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func normalizedValue(_ raw: String, for kind: Token.Kind) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        switch kind {
        case .scope:
            switch value.lowercased() {
            case "transcripts", "transcript": return Scope.transcripts.rawValue
            case "titles", "title": return Scope.titles.rawValue
            default: return nil
            }
        case .person, .folder, .label:
            return value
        case .after, .before:
            return value.lowercased()
        case .lang:
            let code = value.lowercased().replacingOccurrences(of: "_", with: "-")
            let valid = code.range(of: "^[a-z]{2,3}(-[a-z0-9]{2,8})*$", options: .regularExpression) != nil
            return valid ? code : nil
        }
    }

    /// `2026-10-01`, or a count and a unit (`7d`, `2w`, `3m`, `1y`) back from today; the start of that day.
    private static func day(_ value: String, now: Date, calendar: Calendar) -> Date? {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 3, parts[0].count == 4, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) {
            let components = DateComponents(year: year, month: month, day: day)
            guard let date = calendar.date(from: components) else { return nil }
            let check = calendar.dateComponents([.year, .month, .day], from: date)
            return check.year == year && check.month == month && check.day == day ? date : nil
        }
        guard let unit = value.last, let count = Int(value.dropLast()), count >= 0 else { return nil }
        let component: Calendar.Component
        switch unit {
        case "d": component = .day
        case "w": component = .weekOfYear
        case "m": component = .month
        case "y": component = .year
        default: return nil
        }
        return calendar.date(byAdding: component, value: -count, to: calendar.startOfDay(for: now))
    }
}
