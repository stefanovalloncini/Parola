import Accelerate
import Foundation
import FluidAudio

/// Cuts a file as FluidAudio's `ChunkingMode.pauseAligned(maxSeconds: 20)` does, reading one chunk at a time, and turns the words into segments.
enum CohereWindows {
    static let sampleRate = CohereAsrConfig.sampleRate
    static let wholeFileSamples = Int(CohereAsrConfig.maxAudioSeconds) * sampleRate
    static let maxChunkSamples = 20 * sampleRate
    static let searchSamples = 10 * sampleRate
    static let energyWindowSamples = CohereAsrConfig.pauseEnergyWindowSamples
    /// A sliver left at the end of a file holds nothing to hear, and the model refuses one shorter than a frame.
    static let shortestChunkSamples = sampleRate / 10

    typealias Read = (_ start: Int, _ count: Int) throws -> [Float]

    static func plan(sampleCount: Int, read: Read) rethrows -> [Range<Int>] {
        guard sampleCount > 0 else { return [] }
        guard sampleCount > wholeFileSamples else { return [0..<sampleCount] }
        var chunks: [Range<Int>] = []
        var start = 0
        while start < sampleCount {
            let limit = start + maxChunkSamples
            if limit >= sampleCount {
                chunks.append(start..<sampleCount)
                break
            }
            let from = max(start, limit - searchSamples)
            let cut = from + quietestWindowStart(in: try read(from, limit - from))
            let end = max(start + 1, cut)
            chunks.append(start..<end)
            start = end
        }
        return chunks
    }

    /// Where to cut a window that filled the decoder: the quietest point of its middle third, nil when a side would be a sliver.
    static func halfway(in samples: [Float]) -> Int? {
        let third = samples.count / 3
        guard third >= shortestChunkSamples else { return nil }
        return third + quietestWindowStart(in: Array(samples[third..<2 * third]))
    }

    /// Offset of the lowest-energy window stepped through `samples`, the middle when they are shorter than one window.
    static func quietestWindowStart(in samples: [Float]) -> Int {
        guard samples.count > energyWindowSamples else { return samples.count / 2 }
        var quietest = 0
        var lowest = Float.infinity
        samples.withUnsafeBufferPointer { buffer in
            var offset = 0
            while offset + energyWindowSamples < buffer.count {
                var energy: Float = 0
                vDSP_svesq(buffer.baseAddress! + offset, 1, &energy, vDSP_Length(energyWindowSamples))
                if energy < lowest {
                    lowest = energy
                    quietest = offset
                }
                offset += energyWindowSamples
            }
        }
        return quietest
    }

    /// One chunk's text and its word times, which FluidAudio gives on the chunk's own clock.
    struct Decoded: Sendable {
        let range: Range<Int>
        let text: String
        let timings: [TokenTiming]

        /// FluidAudio reports word times on a 10 ms grid, so a chunk's start is rounded to a whole step as its own long-form path does.
        var timeOffset: Double {
            let hop = CohereAsrConfig.MelSpec.hopLength
            return Double((range.lowerBound + hop / 2) / hop * hop) / Double(sampleRate)
        }

        var start: Double { Double(range.lowerBound) / Double(sampleRate) }
        var end: Double { Double(range.upperBound) / Double(sampleRate) }
    }

    struct Word: Equatable, Sendable {
        var text: String
        var start: Double
        var end: Double
        var confidence: Double
        /// Not placed by the alignment heads: punctuation standing alone, or a chunk the heads could not align.
        var estimated = false
        /// From a chunk of Japanese or Chinese, whose words join with no space.
        var spaceless = false
    }

    /// Seconds from the last word a filled decoder placed to the end of its window: what was said there is missing. The whole window when no word has a time.
    static func lostEnd(of chunk: Decoded) -> Double {
        let heard = chunk.timings.map(\.endTime).max().map { chunk.timeOffset + $0 } ?? chunk.start
        return max(0, chunk.end - max(chunk.start, heard))
    }

    /// Punctuation standing alone has no time from the heads, so it sits where the word before it ends; an unaligned chunk shares its span.
    static func words(in chunk: Decoded, spaceless: Bool) -> [Word] {
        let timed = chunk.timings.map { timing in
            Word(
                text: String(timing.token.drop { $0 == "\u{2581}" }),
                start: timing.startTime + chunk.timeOffset,
                end: timing.endTime + chunk.timeOffset,
                confidence: Double(timing.confidence),
                spaceless: spaceless
            )
        }
        let units = spaceless ? [chunk.text] : chunk.text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !timed.isEmpty else { return shared(units.filter { !$0.isEmpty }, of: chunk, spaceless: spaceless) }
        guard !spaceless else {
            return pieces(timed, in: chunk.text) ?? shared([chunk.text], of: chunk, spaceless: true)
        }
        var words: [Word] = []
        var next = 0
        for unit in units {
            if CohereAlignmentTokenizer.normalizeWord(unit).isEmpty {
                let anchor = words.last ?? timed[next < timed.count ? next : timed.count - 1]
                let at = words.isEmpty ? anchor.start : anchor.end
                words.append(Word(text: unit, start: at, end: at, confidence: anchor.confidence, estimated: true))
                continue
            }
            guard next < timed.count else { return timed }
            words.append(Word(text: unit, start: timed[next].start, end: timed[next].end, confidence: timed[next].confidence))
            next += 1
        }
        return next == timed.count ? words : timed
    }

    /// Japanese and Chinese are timed piece by piece; the characters no piece covers (punctuation, characters spelled in bytes) join the piece before them, or the first one.
    private static func pieces(_ timed: [Word], in text: String) -> [Word]? {
        var words = timed
        var cursor = text.startIndex
        var leading = ""
        for index in words.indices where !words[index].text.isEmpty {
            guard let found = text.range(of: words[index].text, range: cursor..<text.endIndex) else { return nil }
            let skipped = String(text[cursor..<found.lowerBound])
            if index == 0 { leading = skipped } else { words[index - 1].text += skipped }
            cursor = found.upperBound
        }
        words[0].text = leading + words[0].text
        words[words.count - 1].text += text[cursor...]
        return words
    }

    private static func shared(_ units: [String], of chunk: Decoded, spaceless: Bool) -> [Word] {
        guard !units.isEmpty else { return [] }
        let step = max(0, chunk.end - chunk.start) / Double(units.count)
        return units.enumerated().map { index, unit in
            Word(
                text: unit, start: chunk.start + Double(index) * step, end: chunk.start + Double(index + 1) * step,
                confidence: 1, estimated: true, spaceless: spaceless
            )
        }
    }

    /// No word starts before the one before it ends and none leaves the file, whatever times the chunks report.
    static func inOrder(_ words: [Word], duration: Double) -> [Word] {
        let limit = max(0, duration)
        var floor = 0.0
        return words.map { word in
            var word = word
            word.start = min(max(word.start, floor), limit)
            word.end = min(max(word.end, word.start), limit)
            floor = word.end
            return word
        }
    }

    static let segmentGapSeconds: Double = 0.8
    static let sentenceWords = 20
    static let maxWordsPerSegment = 60
    private static let sentenceEnders: Set<Character> = [".", "?", "!", "…", "。", "？", "！"]

    /// A new segment at a pause longer than `segmentGapSeconds`, after a sentence once one holds `sentenceWords`, and at `maxWordsPerSegment`.
    static func segments(from words: [Word], includeWords: Bool) -> [TranscriptSegment] {
        var segments: [TranscriptSegment] = []
        var current: [Word] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let id = segments.count
            let text = zip(current, current.dropFirst()).reduce(into: first.text) { text, pair in
                text += (pair.0.spaceless && pair.1.spaceless ? "" : " ") + pair.1.text
            }
            let timings = includeWords
                ? current.enumerated().map { index, word in
                    WordTiming(
                        id: "\(id)-\(index)", word: word.text, start: word.start, end: word.end,
                        probability: word.confidence, estimated: word.estimated ? true : nil
                    )
                }
                : nil
            segments.append(TranscriptSegment(id: id, start: first.start, end: last.end, text: text, words: timings))
            current.removeAll()
        }

        for word in words {
            if let previous = current.last {
                let ended = previous.text.last.map(sentenceEnders.contains) ?? false
                if word.start - previous.end > segmentGapSeconds
                    || current.count >= maxWordsPerSegment
                    || (ended && current.count >= sentenceWords) {
                    flush()
                }
            }
            current.append(word)
        }
        flush()
        return segments
    }

    /// Japanese and Chinese, named or with most letters Han or kana, as FluidAudio's aligner decides it.
    static func isSpaceless(_ text: String, language: CohereAsrConfig.Language?) -> Bool {
        if let language { return language.writesWithoutSpaces }
        let letters = text.unicodeScalars.filter(\.properties.isAlphabetic)
        let hanOrKana = letters.count { scalar in
            [0x3040...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F, 0x20000...0x2FA1F]
                .contains { $0.contains(scalar.value) }
        }
        return !letters.isEmpty && 2 * hanOrKana > letters.count
    }
}
