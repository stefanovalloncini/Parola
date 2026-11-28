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
    /// A side of a line's longest pause heard below this may hold a turn change of its own.
    static let sureSide = LanguageSwitches.windowCertainty
    /// The most hearings a line pays past the two either side of its longest pause: its less sure side, when in doubt,
    /// is heard again between its own longest pauses. Three let that side be cut either side of a short remark, the turn
    /// a line most often drops, or at its turn change when that isn't the line's longest pause.
    static let extraHearings = 3
    /// A side of a line's turn change heard clearly as one language can still hold a turn in another: Whisper heard 7 s
    /// of English then 8 s of Italian as Italian, sure of it, and a 4 s remark before 15 s of Italian too. Such a side is
    /// heard again either side of its own longest pause, on the parts no longer than this.
    static let longestTurnBeside = 2 * longestShortTurn
    /// A short turn and the end of the turn before it, which a line out of doubt can open with.
    static let longestOpening = longestShortTurn + LanguageSwitches.minimumDetectSeconds
    static let openingPauses = 8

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
        pauses(in: samples, from: start, to: end, most: 1, sampleRate: sampleRate).first
    }

    /// The line's `most` longest pauses, in order, with a detect's worth of speech between any two of them and at
    /// either end of the line.
    static func pauses(
        in samples: [Float], from start: Double, to end: Double, most: Int, sampleRate: Int = WhisperKit.sampleRate
    ) -> [ClosedRange<Double>] {
        guard most > 0, end - start >= minimumLineSeconds else { return [] }
        let frame = max(1, Int(frameSeconds * Double(sampleRate)))
        let lower = max(0, Int(start * Double(sampleRate)))
        let upper = min(samples.count, Int(end * Double(sampleRate)))
        guard upper - lower >= 3 * frame else { return [] }
        let levels = WhisperChunks.frameLevels(Array(samples[lower..<upper]), frame: frame)
        guard let speech = WhisperChunks.percentile(levels, 0.9) else { return [] }
        let quiet = levels.map { $0 < speech - pauseBelowSpeech }
        let edge = Int((LanguageSwitches.minimumDetectSeconds / frameSeconds).rounded(.up))
        let shortest = Int((minimumPauseSeconds / frameSeconds).rounded(.up))
        let spoken = quiet.reduce(into: [0]) { $0.append($0.last! + ($1 ? 0 : 1)) }
        var runs: [Range<Int>] = []
        var index = 0
        while index < quiet.count {
            guard quiet[index] else {
                index += 1
                continue
            }
            let run = index..<(quiet[index...].firstIndex(of: false) ?? quiet.count)
            index = run.upperBound
            if run.count >= shortest { runs.append(run) }
        }
        var chosen: [Range<Int>] = []
        for run in runs.sorted(by: { ($1.count, $0.lowerBound) < ($0.count, $1.lowerBound) }) where chosen.count < most {
            let cuts = (chosen + [run]).sorted { $0.lowerBound < $1.lowerBound }
            let between = zip([0..<0] + cuts, cuts + [quiet.count..<quiet.count])
            if between.allSatisfy({ spoken[$1.lowerBound] - spoken[$0.upperBound] >= edge }) { chosen.append(run) }
        }
        let origin = Double(lower) / Double(sampleRate), seconds = Double(frame) / Double(sampleRate)
        return chosen.sorted { $0.lowerBound < $1.lowerBound }.map {
            (origin + Double($0.lowerBound) * seconds)...(origin + Double($0.upperBound) * seconds)
        }
    }
}

extension TurnChange {
    /// The middle of the pause before the voice that runs on into `end`, when that voice lasts no longer than `longest`;
    /// nil when `end` falls in a pause or the voice reaches further back.
    static func voiceRunning(
        into end: Double, from start: Double, in samples: [Float], longest: Double, sampleRate: Int = WhisperKit.sampleRate
    ) -> Double? {
        let frame = max(1, Int(frameSeconds * Double(sampleRate)))
        let lower = max(0, Int(start * Double(sampleRate)))
        let upper = min(samples.count, Int(end * Double(sampleRate)))
        guard upper - lower >= 3 * frame else { return nil }
        let levels = WhisperChunks.frameLevels(Array(samples[lower..<upper]), frame: frame)
        guard let speech = WhisperChunks.percentile(levels, 0.9) else { return nil }
        let quiet = levels.map { $0 < speech - pauseBelowSpeech }
        let shortest = Int((minimumPauseSeconds / frameSeconds).rounded(.up))
        let reach = Int((longest / frameSeconds).rounded())
        guard quiet.last == false else { return nil }
        var index = quiet.count
        while index > 0, quiet.count - index <= reach {
            guard quiet[index - 1] else {
                index -= 1
                continue
            }
            let pause = (quiet[..<index].lastIndex(of: false).map { $0 + 1 } ?? 0)..<index
            guard pause.count >= shortest else {
                index = pause.lowerBound
                continue
            }
            let seconds = Double(frame) / Double(sampleRate)
            return Double(lower) / Double(sampleRate) + Double(pause.lowerBound + pause.upperBound) / 2 * seconds
        }
        return nil
    }

    /// Seconds of speech from `start` to `end`, measured against the speech `around` them: anything as quiet as a pause
    /// under it is none.
    static func voicedSeconds(
        in samples: [Float], from start: Double, to end: Double, against around: Range<Double>, sampleRate: Int = WhisperKit.sampleRate
    ) -> Double {
        let frame = max(1, Int(frameSeconds * Double(sampleRate)))
        func index(_ seconds: Double) -> Int { min(samples.count, max(0, Int(seconds * Double(sampleRate)))) }
        let from = index(start), upper = index(end)
        let reference = index(min(around.lowerBound, start))..<index(max(around.upperBound, end))
        guard upper - from >= frame,
              let speech = WhisperChunks.percentile(WhisperChunks.frameLevels(Array(samples[reference]), frame: frame), 0.9)
        else { return 0 }
        let voiced = WhisperChunks.frameLevels(Array(samples[from..<upper]), frame: frame).count { $0 >= speech - pauseBelowSpeech }
        return Double(voiced) * Double(frame) / Double(sampleRate)
    }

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
    /// A line holding turns in different languages: `languages[0]` up to `changes[0]`, and so on.
    struct Turns: Equatable, Sendable {
        var changes: [Double]
        var languages: [String]
    }

    /// A stretch of a line between two of its pauses, and what it was heard as.
    private struct Part {
        var lower: Double
        var upper: Double
        var heard: [String: Double]?

        func language(among candidates: Set<String>, certainty: Double) -> String? {
            LanguageSwitches.best(of: heard, among: candidates, certainty: certainty)
        }

        func sureness(among candidates: Set<String>) -> Double {
            candidates.map { heard?[$0] ?? 0 }.max() ?? 0
        }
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

        /// A line that pauses is heard either side of its longest pause, and its less sure side, when in doubt, again
        /// between its own longest pauses (`TurnChange.extraHearings`); sides heard clearly in one language are each heard
        /// again either side of their own longest pause (`TurnChange.longestTurnBeside`). Neighbouring stretches in two
        /// clear languages make the line turns, and one clear language over at least half of it is the line's. A line that
        /// doesn't pause is heard whole. `reach` widens the audio heard past the line's outer ends, into the pauses around
        /// it; its pauses and its length are still the line's own.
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
            try await hear(
                from: Double(line.start), to: Double(line.end), at: index, in: samples, among: candidates, over: reach,
                windows: windows, certainty: certainty, sampleRate: sampleRate, detect: detect
            )
        }

        /// A stretch heard as a line from `start` to `end`.
        mutating func hear(
            from start: Double,
            to end: Double,
            at index: Int,
            in samples: [Float],
            among candidates: Set<String>,
            over reach: (start: Double, end: Double)? = nil,
            windows: [HeardWindow] = [],
            certainty: Double = LanguageSwitches.switchCertainty,
            sampleRate: Int,
            detect: Detect
        ) async throws {
            let from = min(start, reach?.start ?? start), to = max(end, reach?.end ?? end)
            func heard(_ lower: Double, _ upper: Double) async throws -> Part {
                let probabilities = try await LanguageSwitches.probabilities(
                    from: lower == start ? from : lower, to: upper == end ? to : upper, in: samples, windows: windows,
                    sampleRate: sampleRate, detect: detect
                )
                return Part(lower: lower, upper: upper, heard: probabilities)
            }
            guard let change = TurnChange.at(in: samples, from: start, to: end, sampleRate: sampleRate) else {
                guard end - start >= LanguageSwitches.minimumDetectSeconds else { return }
                languages[index] = try await heard(start, end).language(among: candidates, certainty: certainty)
                return
            }
            var parts = [try await heard(start, change), try await heard(change, end)]
            let doubtful = parts.indices.filter { parts[$0].sureness(among: candidates) < TurnChange.sureSide }
                .sorted { parts[$0].sureness(among: candidates) < parts[$1].sureness(among: candidates) }
            var cut = false
            for side in doubtful {
                let cuts = TurnChange.pauses(
                    in: samples, from: parts[side].lower, to: parts[side].upper, most: TurnChange.extraHearings - 1,
                    sampleRate: sampleRate
                ).map { ($0.lowerBound + $0.upperBound) / 2 }
                guard !cuts.isEmpty else { continue }
                var pieces: [Part] = []
                for (lower, upper) in zip([parts[side].lower] + cuts, cuts + [parts[side].upper]) {
                    pieces.append(try await heard(lower, upper))
                }
                parts.replaceSubrange(side...side, with: pieces)
                cut = true
                break
            }
            let clear = Set(parts.compactMap { $0.language(among: candidates, certainty: certainty) })
            if !cut, clear.count == 1, let language = clear.first {
                for side in parts.indices.reversed()
                where parts[side].upper - parts[side].lower > TurnChange.longestShortTurn
                    && parts[side].language(among: candidates, certainty: certainty) == language {
                    let whole = parts[side]
                    guard let pause = TurnChange.at(in: samples, from: whole.lower, to: whole.upper, sampleRate: sampleRate)
                    else { continue }
                    var pieces = [
                        Part(lower: whole.lower, upper: pause, heard: whole.heard),
                        Part(lower: pause, upper: whole.upper, heard: whole.heard),
                    ]
                    var turned = false
                    for k in pieces.indices where pieces[k].upper - pieces[k].lower <= TurnChange.longestTurnBeside {
                        pieces[k] = try await heard(pieces[k].lower, pieces[k].upper)
                        turned = turned || pieces[k].language(among: candidates, certainty: certainty).map { $0 != language } == true
                    }
                    if turned { parts.replaceSubrange(side...side, with: pieces) }
                }
            }
            settle(parts, at: index, among: candidates, certainty: certainty, lineSeconds: end - start)
        }

        /// A stretch too short or too unclear to hear takes the language of the one before it, or after it at the start.
        private mutating func settle(
            _ parts: [Part], at index: Int, among candidates: Set<String>, certainty: Double, lineSeconds: Double
        ) {
            let heard = parts.map { $0.language(among: candidates, certainty: certainty) }
            let clear = Set(heard.compactMap { $0 })
            guard clear.count > 1 else {
                let covered = zip(parts, heard).reduce(0.0) { $0 + ($1.1 == nil ? 0 : $1.0.upper - $1.0.lower) }
                languages[index] = covered >= lineSeconds / 2 ? clear.first : nil
                return
            }
            var changes: [Double] = [], spoken: [String] = []
            for (part, language) in zip(parts, LanguageSwitches.filled(heard, default: heard.compactMap { $0 }.first ?? "")) {
                if spoken.last == language { continue }
                if !spoken.isEmpty { changes.append(part.lower) }
                spoken.append(language)
            }
            turns[index] = Turns(changes: changes, languages: spoken)
            languages[index] = spoken.last
        }

        /// A line out of doubt heard on its opening, up to its last pause within `TurnChange.longestOpening` of its start,
        /// or whole when it is no longer than that: a window sure of its language writes a short remark there translated,
        /// or drops it before the turn it writes.
        mutating func hearOpening(
            _ line: TranscriptionSegment,
            at index: Int,
            decodedAs: String,
            in samples: [Float],
            among candidates: Set<String>,
            sampleRate: Int,
            detect: Detect
        ) async throws {
            let start = Double(line.start), end = Double(line.end)
            guard !SpokenText.normalized(line.text).isEmpty else { return }
            let opening = end - start <= TurnChange.longestOpening
                ? end
                : TurnChange.pauses(in: samples, from: start, to: end, most: TurnChange.openingPauses, sampleRate: sampleRate)
                    .map { ($0.lowerBound + $0.upperBound) / 2 }
                    .filter { $0 <= start + TurnChange.longestOpening }
                    .max()
            guard let opening,
                  let other = try await LanguageSwitches.language(
                      from: start, to: opening, in: samples, among: candidates, certainty: LanguageSwitches.switchCertainty,
                      sampleRate: sampleRate, detect: detect
                  ), other != decodedAs else { return }
            if opening == end {
                languages[index] = other
            } else {
                turns[index] = Turns(changes: [opening], languages: [other, decodedAs])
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
            turns[index] = Turns(changes: [change], languages: first ? [other, decodedAs] : [decodedAs, other])
        }
    }
}
