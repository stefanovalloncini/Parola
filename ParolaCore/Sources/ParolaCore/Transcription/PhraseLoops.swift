import Foundation
@preconcurrency import WhisperKit

/// A greedy decode can fall into writing one phrase over and over while the talk goes on: a meeting's four-word phrase
/// came six times over ten seconds, a fourteen-word sentence twice over the sentence after it. A loop that short stays
/// under the compression limit, so no retry sees it. The lines of the window that hold it are decoded again greedily on
/// their own, on to the next line when the loop closed its window. The second decode stands in for them when it doesn't
/// loop, writes the phrase (`writes`), at least what the lines hold less the extra copies, and other words for at least
/// half of what the extra copies hold: the talk the loop stood in for. A phrase said that many times comes back as itself,
/// maybe fewer times, and a decode that writes none of it heard something else; either way the lines stay, unless the
/// phrase was written as often as `RepetitionLoop` calls a runaway: it is cut to one copy, as it is within one line.
enum PhraseLoops {
    typealias Decode = BlankFallbackRescue.Decode

    /// Words in the shortest phrase read as a loop: a word said again and again is someone talking.
    static let shortestPhrase = 2
    static let loopedCopies = 3
    /// A phrase this long written twice back to back is a loop as well.
    static let longPhrase = 8
    /// Seconds of audio decoded again at most, about one decode window.
    static let longestSpan = 28.0

    struct Loop: Equatable {
        /// The window's lines the copies run over.
        var lines: ClosedRange<Int>
        /// Words beyond the first copy.
        var extraWords: Int
        /// The phrases written again and again, as `key` reads their words.
        var phrases: [[String]]
    }

    /// The loops in one window's lines, those that share a line joined into one.
    static func loops(in lines: [TranscriptionSegment]) -> [Loop] {
        let words = lines.enumerated().flatMap { index, line in
            line.text.split(whereSeparator: \.isWhitespace).map { (key: key(String($0)), line: index) }
        }.filter { !$0.key.isEmpty }
        let keys = words.map(\.key)
        var found: [Loop] = []
        var start = 0
        while start < keys.count {
            guard let (length, copies) = run(at: start, in: keys) else {
                start += 1
                continue
            }
            let end = start + length * copies - 1
            let loop = Loop(
                lines: words[start].line...words[end].line, extraWords: length * (copies - 1),
                phrases: [Array(keys[start..<start + length])]
            )
            if let last = found.last, last.lines.upperBound >= loop.lines.lowerBound {
                found[found.count - 1] = Loop(
                    lines: last.lines.lowerBound...max(last.lines.upperBound, loop.lines.upperBound),
                    extraWords: last.extraWords + loop.extraWords, phrases: last.phrases + loop.phrases
                )
            } else {
                found.append(loop)
            }
            start = end + 1
        }
        return found
    }

    /// Each window's loops decoded again; `following` are where the run's other lines start, for a loop that closed its window.
    static func redecoded(
        _ lines: [TranscriptionSegment],
        in samples: [Float],
        options: DecodingOptions,
        following: [Float] = [],
        sampleRate: Int = WhisperKit.sampleRate,
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        var out: [TranscriptionSegment] = []
        var first = 0
        while first < lines.count {
            var end = first + 1
            while end < lines.count, lines[end].seek == lines[first].seek { end += 1 }
            var window = Array(lines[first..<end])
            for loop in loops(in: window).reversed() {
                let held = Array(window[loop.lines])
                let closesWindow = loop.lines.upperBound == window.count - 1
                let recordingEnd = Float(samples.count) / Float(sampleRate)
                if let span = span(
                    of: held, reaching: closesWindow ? nextStart(after: held, among: lines.map(\.start) + following) ?? recordingEnd : nil,
                    sampleCount: samples.count, sampleRate: sampleRate
                ),
                   let again = try await decoded(samples, span, held: held, loop: loop, options: options, decode: decode) {
                    ParolaLog.info(
                        .engineWhisperKit, "decoded a phrase loop again",
                        [.offset: .seconds(Double(held[0].start)), .count: .int(again.count)]
                    )
                    window.replaceSubrange(loop.lines, with: again.map {
                        BlankFallbackRescue.shifted($0, bySamples: span.lowerBound, sampleRate: sampleRate)
                    })
                } else if let cut = RepetitionLoop.cuttingRunaway(held) {
                    ParolaLog.info(.engineWhisperKit, "cut a phrase loop to one copy", [.offset: .seconds(Double(held[0].start))])
                    window.replaceSubrange(loop.lines, with: cut)
                }
            }
            out += window
            first = end
        }
        return out
    }

    private static func decoded(
        _ samples: [Float],
        _ span: Range<Int>,
        held: [TranscriptionSegment],
        loop: Loop,
        options: DecodingOptions,
        decode: Decode
    ) async throws -> [TranscriptionSegment]? {
        let again: [TranscriptionSegment]
        do {
            again = try await decode(Array(samples[span]), BlankFallbackRescue.greedy(options))
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            ParolaLog.error(.engineWhisperKit, "decoding a phrase loop again failed", [.error: .error(error)])
            return nil
        }
        let kept = again.filter {
            BlankFallbackRescue.confident($0, options: options) && !SpokenText.normalized($0.text).isEmpty
                && !WhisperChunks.isSignOff($0)
        }
        let heldKeys = Set(words(of: held)), keptKeys = Set(words(of: kept))
        let otherWords = words(of: kept).count { !heldKeys.contains($0) }
        guard !kept.isEmpty, loops(in: kept).isEmpty, loop.phrases.allSatisfy({ writes($0, in: keptKeys) }),
              words(of: kept).count >= words(of: held).count - loop.extraWords, 2 * otherWords >= loop.extraWords else {
            ParolaLog.info(.engineWhisperKit, "kept a repeated phrase as decoded", [.offset: .seconds(Double(held[0].start))])
            return nil
        }
        return kept
    }

    /// Whether a decode writes at least half of a phrase's words of four letters or more, or of all its words when it has none.
    static func writes(_ phrase: [String], in keys: Set<String>) -> Bool {
        let long = phrase.filter { $0.count >= 4 }
        let words = long.isEmpty ? phrase : long
        return 2 * words.count { keys.contains($0) } >= words.count
    }

    /// The shortest phrase at `start` written again and again straight after it, when it reads as a loop.
    private static func run(at start: Int, in keys: [String]) -> (length: Int, copies: Int)? {
        let remaining = keys.count - start
        guard remaining >= 2 * shortestPhrase else { return nil }
        for length in shortestPhrase...(remaining / 2) where keys[start] == keys[start + length] {
            let phrase = keys[start..<start + length]
            guard !repeatsWithin(phrase) else { continue }
            var copies = 1
            while start + (copies + 1) * length <= keys.count,
                  keys[(start + copies * length)..<(start + (copies + 1) * length)].elementsEqual(phrase) {
                copies += 1
            }
            if copies >= loopedCopies || (length >= longPhrase && copies >= 2) { return (length, copies) }
        }
        return nil
    }

    /// "sì sì" is one word said twice, not a phrase.
    private static func repeatsWithin(_ phrase: ArraySlice<String>) -> Bool {
        let words = Array(phrase)
        return (1..<words.count).contains { unit in
            words.count.isMultiple(of: unit) && words.indices.allSatisfy { words[$0] == words[$0 % unit] }
        }
    }

    private static func nextStart(after held: [TranscriptionSegment], among starts: [Float]) -> Float? {
        let end = held.map(\.end).max() ?? 0
        return starts.filter { $0 >= end }.min()
    }

    private static func span(
        of held: [TranscriptionSegment], reaching next: Float?, sampleCount: Int, sampleRate: Int
    ) -> Range<Int>? {
        guard let start = held.map(\.start).min(), let end = held.map(\.end).max() else { return nil }
        let reach = min(max(end, next ?? end), start + Float(longestSpan))
        let lower = max(0, Int(Double(start) * Double(sampleRate)))
        let upper = min(sampleCount, Int(Double(reach) * Double(sampleRate)))
        return upper > lower ? lower..<upper : nil
    }

    private static func key(_ word: String) -> String {
        word.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func words(of lines: [TranscriptionSegment]) -> [String] {
        lines.flatMap { $0.text.split(whereSeparator: \.isWhitespace).map { key(String($0)) } }.filter { !$0.isEmpty }
    }
}
