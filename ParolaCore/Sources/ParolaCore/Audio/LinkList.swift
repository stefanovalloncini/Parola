import Foundation

/// The links in a text someone typed or pasted, in order, and what in it isn't one.
public struct LinkList: Equatable, Sendable {
    /// Only this much of a text is read, in bytes.
    public static let longestText = 1_000_000
    /// No address Parola takes is longer, in bytes.
    public static let longestAddress = 8_192

    /// Each page once, in the order the text names them.
    public private(set) var links: [URL] = []
    /// How many of the text's links named a page an earlier one already had.
    public private(set) var repeats = 0
    /// The words that belong to no link, one phrase for each unbroken run of them on a line, cut to what a line can show.
    public private(set) var others: [String] = []

    public init() {}

    public init(_ text: String) {
        var text = text
        // A text from the clipboard is a bridged one, which is slow to walk character by character.
        text.makeContiguousUTF8()
        if text.utf8.count > Self.longestText { text = Self.start(of: text) }
        if let only = Self.onlyAddress(in: text) {
            links = [only]
            return
        }
        var seen = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            var words: [Substring] = []
            for word in line.split(whereSeparator: \.isWhitespace) {
                let found = Self.links(in: word)
                guard !found.isEmpty else {
                    words.append(word)
                    continue
                }
                keep(&words)
                for link in found {
                    if seen.insert(SourceLink.key(for: link) ?? link.absoluteString).inserted {
                        links.append(link)
                    } else {
                        repeats += 1
                    }
                }
            }
            keep(&words)
        }
    }

    /// The part of a long text that is read, without the word the cut fell in: half an address is another one.
    private static func start(of text: String) -> String {
        let read = String(decoding: text.utf8.prefix(longestText), as: UTF8.self)
        guard let end = read.lastIndex(where: { $0.isWhitespace || separators.contains($0) }) else { return read }
        return String(read[..<end])
    }

    /// List marks, numbers and quotes around the links are no words of their own.
    private mutating func keep(_ words: inout [Substring]) {
        defer { words = [] }
        guard words.contains(where: { $0.contains(where: \.isLetter) }) else { return }
        others.append(String(words.prefix(60).joined(separator: " ").prefix(60)))
    }

    private static let separators: Set<Character> = [",", ";", "|", "<", ">", "\"", "(", "\u{200B}", "\u{FEFF}"]
    /// What no address holds as it stands: the first of them ends one.
    private static let ends: Set<Character> = ["\"", "<", ">"]
    /// Marks nobody sees and a closing backtick, which are never an address's last character.
    private static let strays: Set<Character> = ["`", "\u{200B}", "\u{2060}", "\u{FEFF}"]
    private static let trailing: Set<Character> = [".", ",", ";", ":", "!", "?", "'", "|", "*", "(", "[", "’", "”", "»", "…"]
    private static let brackets: [Character: Character] = [")": "(", "]": "[", "}": "{"]

    /// A text that is one address and nothing else, whose last character is its own.
    private static func onlyAddress(in text: String) -> URL? {
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        guard word.utf8.count <= longestAddress, !word.contains(where: \.isWhitespace), starts(in: word) == [word.startIndex] else { return nil }
        return url(from: word)
    }

    /// Where the addresses in a word begin. One can carry another inside it, so the next one counts only after a separator.
    private static func starts(in word: Substring) -> [String.Index] {
        var starts: [String.Index] = []
        var previous: Character?
        for index in word.indices {
            let character = word[index]
            defer { previous = character }
            guard character == "h" || character == "H", starts.isEmpty || previous.map(separators.contains) == true else { continue }
            let scheme = word[index...].prefix(8).lowercased()
            if scheme.hasPrefix("http://") || scheme == "https://" { starts.append(index) }
        }
        return starts
    }

    private static func links(in word: Substring) -> [URL] {
        let starts = starts(in: word)
        return starts.indices.compactMap { position in
            let end = position + 1 < starts.count ? starts[position + 1] : word.endIndex
            let address = word[starts[position]..<end].prefix { !ends.contains($0) }
            guard address.utf8.count <= longestAddress else { return nil }
            return url(from: trimmed(address))
        }
    }

    /// The address without the punctuation of the sentence it stands in; a closing bracket stays when the address opened it.
    private static func trimmed(_ text: Substring) -> Substring {
        var text = text
        var spare: [Character: Int] = [:]
        for character in text {
            if brackets[character] != nil { spare[character, default: 0] += 1 }
            for (closing, opening) in brackets where opening == character { spare[closing, default: 0] -= 1 }
        }
        while let last = text.last {
            if brackets[last] != nil {
                guard spare[last, default: 0] > 0 else { break }
                spare[last, default: 0] -= 1
            } else if trailing.contains(last) || strays.contains(last) {
                for (closing, opening) in brackets where opening == last { spare[closing, default: 0] += 1 }
            } else {
                break
            }
            text.removeLast()
        }
        return text
    }

    private static func url(from text: Substring) -> URL? {
        var text = text.prefix { !ends.contains($0) }
        while let last = text.last, strays.contains(last) { text.removeLast() }
        guard let url = URL(string: String(text)), url.isWebLink else { return nil }
        return url
    }
}
