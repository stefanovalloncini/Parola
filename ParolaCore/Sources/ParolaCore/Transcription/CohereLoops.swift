import Foundation

/// Over voices it can't follow, Cohere writes the same few words until its window is full: "le" sixty times over a memo's
/// far voices. Such a run comes down to one copy; a repetition short enough to be someone talking stays.
enum CohereLoops {
    static func cut(_ words: [CohereWindows.Word]) -> [CohereWindows.Word] {
        let spoken = words.indices.compactMap { index -> (index: Int, key: String)? in
            let key = words[index].text.lowercased().filter { $0.isLetter || $0.isNumber }
            return key.isEmpty ? nil : (index, key)
        }
        let keys = spoken.map(\.key)
        var kept: [CohereWindows.Word] = []
        var from = 0
        var at = 0
        while at < spoken.count {
            guard let loop = loop(in: keys, at: at) else {
                at += 1
                continue
            }
            kept += words[from..<spoken[at + loop.phrase].index]
            at += loop.length
            from = at < spoken.count ? spoken[at].index : words.count
        }
        return kept + words[from...]
    }

    /// The loop that starts at `start`: the words in its phrase, and in all its copies with one it broke off part way.
    private static func loop(in keys: [String], at start: Int) -> (phrase: Int, length: Int)? {
        for phrase in 1...RepetitionLoop.longestRunawayPhrase where start + 2 * phrase <= keys.count {
            var end = start + phrase
            while end < keys.count, keys[end] == keys[end - phrase] { end += 1 }
            if (end - start) / phrase >= RepetitionLoop.runawayCopies(phraseLength: phrase) { return (phrase, end - start) }
        }
        return nil
    }
}
