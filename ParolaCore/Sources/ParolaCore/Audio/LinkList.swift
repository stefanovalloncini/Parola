import Foundation

/// The links in a text someone typed or pasted, in order, and what in it isn't one.
public struct LinkList: Equatable, Sendable {
    /// Each page once, in the order the text names them.
    public private(set) var links: [URL] = []
    /// How many of the text's links named a page an earlier one already had.
    public private(set) var repeats = 0
    /// The words that belong to no link, one phrase for each unbroken run of them on a line.
    public private(set) var others: [String] = []

    public init() {}

    public init(_ text: String) {
        var seen = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            var words: [String] = []
            for word in line.split(whereSeparator: \.isWhitespace) {
                let found = Self.links(in: word)
                guard !found.isEmpty else {
                    words.append(String(word))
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

    /// List marks, numbers and quotes around the links are no words of their own.
    private mutating func keep(_ words: inout [String]) {
        defer { words = [] }
        let phrase = words.joined(separator: " ")
        if phrase.contains(where: \.isLetter) { others.append(phrase) }
    }

    private static let separators: Set<Character> = [",", ";", "|", "<", ">", "\"", "("]
    private static let trailing: Set<Character> = [".", ",", ";", ":", "!", "?", "'", "\"", "|", "<", ">", "*", "’", "”", "»", "…"]
    private static let brackets: [Character: Character] = [")": "(", "]": "[", "}": "{"]

    /// A word holds several links only where a separator stands before the next one: an address can carry another inside it.
    private static func links(in word: Substring) -> [URL] {
        var starts: [String.Index] = []
        var index = word.startIndex
        while index < word.endIndex {
            let rest = word[index...]
            if rest.lowercased().hasPrefix("http"), rest.range(of: #"^https?://"#, options: [.regularExpression, .caseInsensitive]) != nil,
               starts.isEmpty || separators.contains(word[word.index(before: index)]) {
                starts.append(index)
            }
            index = word.index(after: index)
        }
        return starts.indices.compactMap { position in
            let end = position + 1 < starts.count ? starts[position + 1] : word.endIndex
            return link(from: word[starts[position]..<end])
        }
    }

    private static func link(from text: Substring) -> URL? {
        var text = text
        while let last = text.last {
            if let opening = brackets[last] {
                guard text.count(where: { $0 == last }) > text.count(where: { $0 == opening }) else { break }
            } else if !trailing.contains(last), !(last == "(" || last == "[") {
                break
            }
            text.removeLast()
        }
        guard let url = URL(string: String(text)), url.isWebLink else { return nil }
        return url
    }
}
