import Foundation

/// What a person typed in a library search: words outside quotes search as they always have, and each quoted phrase has to appear whole.
public struct LibrarySearchQuery: Sendable, Equatable {
    /// The text outside quotes, as one string.
    public let plain: String
    /// Each quoted phrase with its inner spacing collapsed; empty pairs are dropped.
    public let phrases: [String]

    private static let quotes: Set<Character> = ["\"", "\u{201C}", "\u{201D}", "\u{201E}", "\u{00AB}", "\u{00BB}"]

    /// Any quote character opens or closes a phrase, so a smart-quote field and a straight one read the same; an unclosed one runs to the end.
    public init(_ text: String) {
        var outside: [String] = []
        var phrases: [String] = []
        var current = ""
        var insideQuotes = false
        func flush() {
            if insideQuotes {
                let phrase = current.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !phrase.isEmpty { phrases.append(phrase) }
            } else {
                outside.append(current)
            }
            current = ""
        }
        for character in text {
            if Self.quotes.contains(character) {
                flush()
                insideQuotes.toggle()
            } else {
                current.append(character)
            }
        }
        flush()
        self.plain = outside.joined(separator: " ")
        self.phrases = phrases
    }

    /// What Find in the transcript should look for: the first phrase when there is one, else the words as typed.
    public var findText: String {
        phrases.first ?? plain.trimmingCharacters(in: .whitespaces)
    }
}
