import Foundation

/// Cuts segments into sentences or single words for an export. A word keeps its own timing when the segment's word
/// timings line up with its text; otherwise it takes the share of the segment its characters fill. A sentence ends at
/// its closing punctuation, where the speaker changes or, outside captions, at a stored paragraph break, and may run
/// across segments. A segment's translation goes with the piece its last word falls in.
enum ExportPieces {
    static func split(
        _ segments: [TranscriptSegment], translation: [Int: String], byWord: Bool, paragraphBreaks: Bool = true
    ) -> (segments: [TranscriptSegment], translation: [Int: String]) {
        var pieces: [Piece] = []
        var open: Piece?
        var translations: [Int: [String]] = [:]
        for segment in segments {
            let label = Format.presentationSpeakerLabel(segment.speaker)
            if let current = open, current.label != label || (paragraphBreaks && segment.paragraphBreak == true) {
                pieces.append(current)
                open = nil
            }
            let tokens = Token.tokens(of: segment)
            guard !tokens.isEmpty else { continue }
            for (index, token) in tokens.enumerated() {
                var piece = open ?? Piece(head: segment, label: label, start: token.start)
                piece.add(token, opensSegment: index == 0)
                if byWord || token.endsSentence {
                    pieces.append(piece)
                    open = nil
                } else {
                    open = piece
                }
            }
            let lastPiece = open == nil ? pieces.count - 1 : pieces.count
            if let text = translation[segment.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                translations[lastPiece, default: []].append(text)
            }
        }
        if let open { pieces.append(open) }
        return (
            pieces.enumerated().map { index, piece in piece.segment(id: index) },
            translations.mapValues { ScriptSpacing.joined($0) }
        )
    }

    private struct Token {
        let text: String
        let start: Double
        let end: Double
        let word: WordTiming?

        var endsSentence: Bool { TranscriptParagraphRule.endsSentence(text) }

        static func tokens(of segment: TranscriptSegment) -> [Token] {
            let texts = segment.text.split(whereSeparator: \.isWhitespace).map(String.init)
            if let words = segment.words, words.count == texts.count {
                return zip(texts, words).map { Token(text: $0, start: $1.start, end: $1.end, word: $1) }
            }
            let total = Double(texts.reduce(0) { $0 + $1.count } + max(texts.count - 1, 0))
            var position = 0
            return texts.map { text in
                let start = segment.start + segment.duration * Double(position) / total
                let end = segment.start + segment.duration * Double(position + text.count) / total
                position += text.count + 1
                return Token(text: text, start: start, end: end, word: nil)
            }
        }
    }

    private struct Piece {
        let head: TranscriptSegment
        let label: String?
        let start: Double
        var end = 0.0
        var text = ""
        var words: [WordTiming]? = []

        init(head: TranscriptSegment, label: String?, start: Double) {
            self.head = head
            self.label = label
            self.start = start
        }

        /// Words of one segment keep the space it writes between them.
        mutating func add(_ token: Token, opensSegment: Bool) {
            text += (opensSegment ? ScriptSpacing.separator(between: text, and: token.text) : text.isEmpty ? "" : " ") + token.text
            end = max(end, token.end)
            if let word = token.word { words?.append(word) } else { words = nil }
        }

        func segment(id: Int) -> TranscriptSegment {
            TranscriptSegment(
                id: id, start: start, end: end, text: text, speaker: head.speaker, words: words
            )
        }
    }
}
