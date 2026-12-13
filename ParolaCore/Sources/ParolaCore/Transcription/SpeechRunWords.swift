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
        var heldBefore = ""
        for run in runs {
            let text = run.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let start = run.start, let end = run.end {
                words.append(WordTiming(
                    id: "\(segmentID)-\(words.count)",
                    word: heldBefore + text,
                    start: start,
                    end: end,
                    probability: run.confidence ?? 1
                ))
                heldBefore = ""
            } else if words.isEmpty {
                heldBefore += text
            } else {
                words[words.count - 1].word += text
            }
        }
        return words
    }
}
