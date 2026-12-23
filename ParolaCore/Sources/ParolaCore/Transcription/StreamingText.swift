import Foundation

/// Helpers for rendering a growing partial transcript as it streams in.
public enum StreamingText {
    /// The trailing `maxChars` of `text`, advanced past a leading half word so the cut never
    /// starts mid-word. A single unbreakable word longer than the cap is returned cut as-is.
    public static func tail(of text: String, maxChars: Int) -> String {
        guard maxChars > 0 else { return "" }
        guard let cutStart = text.index(text.endIndex, offsetBy: -maxChars, limitedBy: text.startIndex),
              cutStart > text.startIndex else { return text }
        var start = ScriptSpacing.firstCut(in: text, from: cutStart, before: text.endIndex) ?? cutStart
        while start < text.endIndex, text[start].isWhitespace {
            start = text.index(after: start)
        }
        guard start < text.endIndex else { return String(text[cutStart...]) }
        return String(text[start...])
    }

    /// The opening `maxChars` of `text`, drawn back to the last whole word that fits, with no space after it.
    public static func head(of text: String, maxChars: Int) -> String {
        guard maxChars > 0 else { return "" }
        guard let cutEnd = text.index(text.startIndex, offsetBy: maxChars, limitedBy: text.endIndex),
              cutEnd < text.endIndex else { return text }
        var end = ScriptSpacing.lastCut(in: text, from: cutEnd, after: text.startIndex) ?? cutEnd
        while end > text.startIndex, text[text.index(before: end)].isWhitespace {
            end = text.index(before: end)
        }
        return String(text[..<end])
    }
}
