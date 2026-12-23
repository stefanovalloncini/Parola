import Foundation

/// Joins stretches of speech as their script writes them, and says where a line of it can be cut: at a space, or
/// anywhere between two characters of Chinese or Japanese, which put none between sentences either.
public enum ScriptSpacing {
    /// `pieces` as one text, empty ones left out.
    public static func joined(_ pieces: some Sequence<String>) -> String {
        var text = ""
        var last = ""
        for piece in pieces where !piece.isEmpty {
            text += separator(between: last, and: piece) + piece
            last = piece
        }
        return text
    }

    /// What goes between two pieces: nothing when either is empty or both meet in Chinese or Japanese, else a space.
    public static func separator(between first: String, and second: String) -> String {
        guard !first.isEmpty, !second.isEmpty else { return "" }
        return isUnspaced(first.unicodeScalars.reversed()) && isUnspaced(second.unicodeScalars) ? "" : " "
    }

    /// The first place from `index` on where `text` can be cut without splitting a word; nil when there is none before `limit`.
    public static func firstCut<Text: BidirectionalCollection<Character>>(
        in text: Text, from index: Text.Index, before limit: Text.Index
    ) -> Text.Index? {
        var index = index
        while index < limit {
            if canCut(text, at: index) { return index }
            index = text.index(after: index)
        }
        return nil
    }

    /// The last such place from `index` back; nil when there is none after `limit`.
    public static func lastCut<Text: BidirectionalCollection<Character>>(
        in text: Text, from index: Text.Index, after limit: Text.Index
    ) -> Text.Index? {
        var index = index
        while index > limit {
            if canCut(text, at: index) { return index }
            index = text.index(before: index)
        }
        return nil
    }

    private static func canCut<Text: BidirectionalCollection<Character>>(_ text: Text, at index: Text.Index) -> Bool {
        guard index > text.startIndex, index < text.endIndex else { return true }
        let before = text[text.index(before: index)], after = text[index]
        if before.isWhitespace || after.isWhitespace { return true }
        return !CaptionScript.closers.contains(after) && !CaptionScript.openers.contains(before)
            && separator(between: String(before), and: String(after)).isEmpty
    }

    /// Punctuation both kinds of script use, such as a full stop, takes the kind of the character beyond it.
    private static func isUnspaced(_ scalars: some Sequence<Unicode.Scalar>) -> Bool {
        for scalar in scalars {
            if unspaced.contains(where: { $0.contains(scalar.value) }) { return true }
            guard CharacterSet.punctuationCharacters.contains(scalar) else { return false }
        }
        return false
    }

    private static let unspaced: [ClosedRange<UInt32>] = [
        0x3001...0x30FF, 0x3100...0x312F, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF01...0xFF9F, 0x20000...0x323AF,
    ]
}
