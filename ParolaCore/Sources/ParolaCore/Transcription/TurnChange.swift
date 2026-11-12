import Foundation
@preconcurrency import WhisperKit

/// Whisper writes a window in one language, and a line that runs over the end of one turn and the start of the next
/// comes out in the longer turn's language: the shorter one is dropped or translated, and hearing the whole line gives
/// the longer one too. The turns meet at a pause, so the line is heard either side of its longest one.
enum TurnChange {
    /// Shorter lines can't hold two turns long enough to hear.
    static let minimumLineSeconds = 2 * LanguageSwitches.minimumDetectSeconds + minimumPauseSeconds
    static let minimumPauseSeconds = 0.3
    /// A stretch this many dB under the line's speech is a pause. Babble and cafe noise sit closer to speech than this,
    /// so a line over them is heard whole.
    static let pauseBelowSpeech: Float = 20
    static let frameSeconds = 0.1
    /// A line from a window sure of its language is heard only on a side this short: a turn longer than this is
    /// one Whisper hears.
    static let longestShortTurn = 5.0

    /// The middle of the line's longest pause with at least `LanguageSwitches.minimumDetectSeconds` of speech either
    /// side; nil when it has none.
    static func at(
        in samples: [Float], from start: Double, to end: Double, sampleRate: Int = WhisperKit.sampleRate
    ) -> Double? {
        pause(in: samples, from: start, to: end, sampleRate: sampleRate).map { ($0.lowerBound + $0.upperBound) / 2 }
    }

    static func pause(
        in samples: [Float], from start: Double, to end: Double, sampleRate: Int = WhisperKit.sampleRate
    ) -> ClosedRange<Double>? {
        guard end - start >= minimumLineSeconds else { return nil }
        let frame = max(1, Int(frameSeconds * Double(sampleRate)))
        let lower = max(0, Int(start * Double(sampleRate)))
        let upper = min(samples.count, Int(end * Double(sampleRate)))
        guard upper - lower >= 3 * frame else { return nil }
        let levels = WhisperChunks.frameLevels(Array(samples[lower..<upper]), frame: frame)
        guard let speech = WhisperChunks.percentile(levels, 0.9) else { return nil }
        let quiet = levels.map { $0 < speech - pauseBelowSpeech }
        let edge = Int((LanguageSwitches.minimumDetectSeconds / frameSeconds).rounded(.up))
        let shortest = Int((minimumPauseSeconds / frameSeconds).rounded(.up))
        let spoken = quiet.reduce(into: [0]) { $0.append($0.last! + ($1 ? 0 : 1)) }
        var best: Range<Int>?
        var index = 0
        while index < quiet.count {
            guard quiet[index] else {
                index += 1
                continue
            }
            let run = index..<(quiet[index...].firstIndex(of: false) ?? quiet.count)
            index = run.upperBound
            guard run.count >= shortest, spoken[run.lowerBound] >= edge,
                  spoken[quiet.count] - spoken[run.upperBound] >= edge else { continue }
            if run.count > best?.count ?? 0 { best = run }
        }
        guard let best else { return nil }
        let origin = Double(lower) / Double(sampleRate), seconds = Double(frame) / Double(sampleRate)
        return (origin + Double(best.lowerBound) * seconds)...(origin + Double(best.upperBound) * seconds)
    }
}

extension TurnChange {
    /// The samples from `start` to the middle of the first pause after a detect's worth of speech, once speech goes on
    /// past it: a turn the person finished, whatever follows. Nil while there is none.
    static func finishedTurn(in samples: [Float], from start: Int, sampleRate: Int = WhisperKit.sampleRate) -> Range<Int>? {
        let frame = max(1, Int(frameSeconds * Double(sampleRate)))
        let lower = max(0, start)
        guard samples.count - lower >= 3 * frame else { return nil }
        let levels = WhisperChunks.frameLevels(Array(samples[lower...]), frame: frame)
        guard let speech = WhisperChunks.percentile(levels, 0.9) else { return nil }
        let quiet = levels.map { $0 < speech - pauseBelowSpeech }
        let edge = Int((LanguageSwitches.minimumDetectSeconds / frameSeconds).rounded(.up))
        let shortest = Int((minimumPauseSeconds / frameSeconds).rounded(.up))
        var spoken = 0
        var index = 0
        while index < quiet.count {
            guard quiet[index] else {
                spoken += 1
                index += 1
                continue
            }
            let end = quiet[index...].firstIndex(of: false) ?? quiet.count
            if end - index >= shortest, spoken >= edge, end < quiet.count {
                return lower..<lower + (index + end) * frame / 2
            }
            index = end
        }
        return nil
    }
}

extension LanguageSwitches {
    /// A line holding two turns: `first` up to `at`, `second` after it.
    struct Turns: Equatable, Sendable {
        var at: Double
        var first: String
        var second: String
    }

    /// The language each line was heard in, and the lines heard as two turns.
    struct Hearing {
        var languages: [String?]
        var turns: [Int: Turns] = [:]

        init(count: Int) {
            languages = Array(repeating: nil, count: count)
        }

        func switches(from language: String) -> Bool {
            !turns.isEmpty || languages.contains { $0 != nil && $0 != language }
        }

        /// A line that pauses is heard either side of its longest pause: two clear languages there make it two turns,
        /// and one clear language on its longer side is the line's. `reach` widens the audio heard past the line's
        /// outer ends, into the pauses around it; its pause and its length are still the line's own.
        mutating func hear(
            _ line: TranscriptionSegment,
            at index: Int,
            in samples: [Float],
            among candidates: Set<String>,
            over reach: (start: Double, end: Double)? = nil,
            windows: [HeardWindow] = [],
            certainty: Double = LanguageSwitches.switchCertainty,
            sampleRate: Int,
            detect: Detect
        ) async throws {
            guard !SpokenText.normalized(line.text).isEmpty else { return }
            let start = Double(line.start), end = Double(line.end)
            let from = min(start, reach?.start ?? start), to = max(end, reach?.end ?? end)
            func heard(from start: Double, to end: Double) async throws -> String? {
                try await LanguageSwitches.language(
                    from: start, to: end, in: samples, among: candidates, certainty: certainty, windows: windows,
                    sampleRate: sampleRate, detect: detect
                )
            }
            guard let change = TurnChange.at(in: samples, from: start, to: end, sampleRate: sampleRate) else {
                guard end - start >= LanguageSwitches.minimumDetectSeconds else { return }
                languages[index] = try await heard(from: from, to: to)
                return
            }
            let first = try await heard(from: from, to: change)
            let second = try await heard(from: change, to: to)
            switch (first, second) {
            case let (first?, second?) where first != second:
                turns[index] = Turns(at: change, first: first, second: second)
                languages[index] = second
            case (let first?, _?):
                languages[index] = first
            case (let first?, nil):
                languages[index] = change - start >= end - change ? first : nil
            case (nil, let second?):
                languages[index] = end - change >= change - start ? second : nil
            case (nil, nil):
                languages[index] = nil
            }
        }

        /// A line decoded as `decodedAs` from a window sure of it, heard only on the shorter side of its longest pause.
        mutating func hearShortTurn(
            _ line: TranscriptionSegment,
            at index: Int,
            decodedAs: String,
            in samples: [Float],
            among candidates: Set<String>,
            sampleRate: Int,
            detect: Detect
        ) async throws {
            let start = Double(line.start), end = Double(line.end)
            guard !SpokenText.normalized(line.text).isEmpty,
                  let change = TurnChange.at(in: samples, from: start, to: end, sampleRate: sampleRate) else { return }
            let first = change - start <= end - change
            guard (first ? change - start : end - change) <= TurnChange.longestShortTurn,
                  let other = try await LanguageSwitches.language(
                      from: first ? start : change, to: first ? change : end, in: samples, among: candidates,
                      certainty: LanguageSwitches.switchCertainty, sampleRate: sampleRate, detect: detect
                  ), other != decodedAs else { return }
            turns[index] = first
                ? Turns(at: change, first: other, second: decodedAs)
                : Turns(at: change, first: decodedAs, second: other)
        }
    }
}
