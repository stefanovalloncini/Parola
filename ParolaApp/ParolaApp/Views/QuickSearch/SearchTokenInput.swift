import Foundation
import ParolaCore

/// The rules a token field follows: a typed `key:value` becomes a chip once a space ends it, and a value completes after its colon.
enum SearchTokenInput {
    private static let quotes: Set<Character> = ["\"", "\u{201C}", "\u{201D}", "\u{201E}", "\u{00AB}", "\u{00BB}"]
    private static let completable: Set<String> = ["person", "folder", "label", "lang", "in"]

    /// Moves every finished token out of `text` into `chips`. A word still being typed stays where it is.
    static func settle(chips: [LibrarySearchQuery.Token], text: String) -> (chips: [LibrarySearchQuery.Token], text: String) {
        guard text.last?.isWhitespace == true else { return (chips, text) }
        var chips = chips
        var kept: [String] = []
        for word in words(of: text) {
            if let token = token(from: word) {
                if !chips.contains(token) { chips.append(token) }
            } else {
                kept.append(word)
            }
        }
        guard kept.count < words(of: text).count else { return (chips, text) }
        return (chips, kept.isEmpty ? "" : kept.joined(separator: " ") + " ")
    }

    /// The token and the typed part of its value when the word under the caret is `key:partial` for a key that completes.
    static func completionContext(in text: String) -> (token: String, prefix: String)? {
        guard text.last?.isWhitespace != true, let word = words(of: text).last, let colon = word.firstIndex(of: ":") else { return nil }
        let key = String(word[..<colon]).lowercased()
        guard completable.contains(key) else { return nil }
        let prefix = word[word.index(after: colon)...].filter { !quotes.contains($0) }
        return (key, String(prefix))
    }

    /// Whitespace-separated words, with a quoted stretch kept whole.
    static func words(of text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var insideQuotes = false
        for character in text {
            if quotes.contains(character) {
                insideQuotes.toggle()
                current.append(character)
            } else if character.isWhitespace, !insideQuotes {
                if !current.isEmpty { words.append(current) }
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    private static func token(from word: String) -> LibrarySearchQuery.Token? {
        let parsed = LibrarySearchQuery(word)
        guard parsed.tokens.count == 1, !parsed.hasText else { return nil }
        return parsed.tokens.first
    }

    /// Drops the word under the caret, the one a completion replaces.
    static func removingLastWord(of text: String) -> String {
        let all = words(of: text)
        return all.dropLast().joined(separator: " ")
    }
}
