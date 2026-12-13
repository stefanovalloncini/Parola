import Foundation

struct SpeechRun: Sendable, Equatable {
    let text: String
    let start: Double?
    let end: Double?
    let confidence: Double?
}

enum SpeechRunWords {
    static func words(from runs: [SpeechRun], segmentID: Int) -> [WordTiming] {
        var words: [WordTiming] = []
        var held = ""
        var spaceBefore = false
        for run in runs {
            let text = run.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let leadingSpace = spaceBefore || run.text.first?.isWhitespace == true
            spaceBefore = run.text.last?.isWhitespace == true
            guard !text.isEmpty else { continue }
            let joint = leadingSpace ? " " : ""
            if let start = run.start, let end = run.end {
                words.append(WordTiming(
                    id: "\(segmentID)-\(words.count)",
                    word: held.isEmpty ? text : held + joint + text,
                    start: start,
                    end: end,
                    probability: run.confidence ?? 1
                ))
                held = ""
            } else if words.isEmpty {
                held = held.isEmpty ? text : held + joint + text
            } else {
                words[words.count - 1].word += joint + text
            }
        }
        return words
    }
}
