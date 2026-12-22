import Foundation

/// Joins stretches of speech as their script writes them: with a space, or with none between two characters of a script
/// that puts none between words (Chinese, Japanese, Thai, Lao, Khmer, Burmese).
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

    /// What goes between two pieces: nothing when either is empty or both meet in a script without spaces, else a space.
    public static func separator(between first: String, and second: String) -> String {
        guard !first.isEmpty, !second.isEmpty else { return "" }
        return isUnspaced(first.unicodeScalars.reversed()) && isUnspaced(second.unicodeScalars) ? "" : " "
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
        0x3000...0x30FF, 0x3100...0x312F, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF01...0xFF9F, 0x20000...0x323AF,
        0x0E00...0x0EFF, 0x1000...0x109F, 0xA9E0...0xA9FF, 0xAA60...0xAA7F, 0x1780...0x17FF, 0x19E0...0x19FF,
    ]
}
