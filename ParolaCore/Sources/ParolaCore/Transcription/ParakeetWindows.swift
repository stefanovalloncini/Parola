import Foundation
@preconcurrency import FluidAudio

/// Where Parakeet decodes. Parakeet TDT v3 returns nothing at all for some windows that open inside speech, depending
/// on the exact cut (FluidInference/FluidAudio#909), so windows open in the pause before speech, never hold a long
/// pause, and a window that carries speech but comes back near-empty is decoded again from a start a few frames away.
enum ParakeetWindows {
    static let sampleRate = 16_000
    static let frameSamples = 320
    static let frameSeconds = Double(frameSamples) / Double(sampleRate)

    struct Layout: Sendable {
        var maxWindowSeconds: Double = 14.5
        var minPauseSeconds: Double = 0.3
        var bridgePauseSeconds: Double = 1.0
        var padSeconds: Double = 0.2
        var minWindowSamples = 4_800
        /// A word stays above the pause level this long; a click or a knock drops back within a frame or two.
        var shortestWordSeconds: Double = 0.1
        /// Short bursts adding up to this much are faint syllables rather than a stray noise.
        var leastBurstSeconds: Double = 0.5

        static let standard = Layout()
    }

    struct Window: Equatable, Sendable {
        let start: Int
        let end: Int
    }

    /// One dBFS level per 20 ms frame, fed block by block so a long file never has to sit in memory whole.
    struct LevelMeter {
        private(set) var levels: [Float] = []
        private var sum: Float = 0
        private var count = 0

        mutating func add(_ samples: UnsafeBufferPointer<Float>) {
            for sample in samples {
                sum += sample * sample
                count += 1
                if count == ParakeetWindows.frameSamples { close() }
            }
        }

        mutating func finish() -> [Float] {
            if count > 0 { close() }
            return levels
        }

        private mutating func close() {
            levels.append(10 * log10(sum / Float(count) + 1e-12))
            sum = 0
            count = 0
        }
    }

    static func levels(of samples: [Float]) -> [Float] {
        var meter = LevelMeter()
        samples.withUnsafeBufferPointer { meter.add($0) }
        return meter.finish()
    }

    /// The level at or under which a frame counts as a pause, nil when the audio has no pauses quiet enough to cut on
    /// (steady noise, or speech from end to end).
    static func pauseCeiling(_ levels: [Float]) -> Float? {
        guard levels.count >= 20 else { return nil }
        let sorted = levels.sorted()
        let floor = max(sorted[sorted.count / 20], -90)
        let speech = sorted[min(sorted.count - 1, sorted.count * 49 / 50)]
        let spread = speech - floor
        guard spread >= 15 else { return nil }
        return floor + 0.3 * spread
    }

    static func plan(levels: [Float], sampleCount: Int, layout: Layout = .standard) -> [Window] {
        guard sampleCount >= layout.minWindowSamples, !levels.isEmpty else { return [] }
        let ceiling = pauseCeiling(levels)
        let regions = speechRegions(levels: levels, ceiling: ceiling, layout: layout)
        let smooth = smoothed(levels)
        let frames = levels.count
        let maxLength = Int(layout.maxWindowSeconds / frameSeconds)
        let pad = Int(layout.padSeconds / frameSeconds)
        let bridge = Int(layout.bridgePauseSeconds / frameSeconds)
        let minFrames = (layout.minWindowSamples + frameSamples - 1) / frameSamples

        var cuts: [(start: Int, end: Int)] = []
        var index = 0
        while index < regions.count {
            var start = max(cuts.last?.end ?? 0, regions[index].lowerBound - pad)
            var end = regions[index].upperBound
            var next = index + 1
            while next < regions.count,
                  regions[next].lowerBound - end <= bridge,
                  min(frames, regions[next].upperBound + pad) - start <= maxLength {
                end = regions[next].upperBound
                next += 1
            }
            while min(frames, end + pad) - start > maxLength {
                let latest = min(start + maxLength, min(frames, end + pad) - minFrames)
                let valley = deepestFrame(in: (start + maxLength / 2)..<max(latest, start + maxLength / 2 + 1), of: smooth)
                cuts.append((start, valley))
                start = valley
            }
            let following = next < regions.count ? regions[next].lowerBound - pad : frames
            cuts.append((start, min(frames, end + pad, max(end, (end + following) / 2))))
            index = next
        }
        return cuts.compactMap { cut in
            let start = cut.start * frameSamples
            let end = min(sampleCount, cut.end * frameSamples)
            guard end - start >= layout.minWindowSamples,
                  holdsSpeech(levels[min(cut.start, frames)..<min(cut.end, frames)], ceiling: ceiling, layout: layout)
            else { return nil }
            return Window(start: start, end: end)
        }
    }

    /// Parakeet writes a stock word over a window of noise, so a window whose sound never lasts as long as a word is not decoded.
    private static func holdsSpeech(_ frames: ArraySlice<Float>, ceiling: Float?, layout: Layout) -> Bool {
        guard let ceiling else { return true }
        var run = 0
        var longest = 0
        var loud = 0
        for level in frames {
            run = level > ceiling ? run + 1 : 0
            longest = max(longest, run)
            if level > ceiling { loud += 1 }
        }
        return Double(longest) * frameSeconds >= layout.shortestWordSeconds - frameSeconds / 2
            || Double(loud) * frameSeconds >= layout.leastBurstSeconds - frameSeconds / 2
    }

    static func voicedSeconds(in window: Window, levels: [Float], ceiling: Float?) -> Double {
        let first = window.start / frameSamples
        let last = min(levels.count, (window.end + frameSamples - 1) / frameSamples)
        guard last > first else { return 0 }
        guard let ceiling else { return Double(last - first) * frameSeconds }
        return Double(levels[first..<last].count { $0 > ceiling }) * frameSeconds
    }

    /// Fewer than one word per four seconds of speech-level audio: the window decoded blank, not quiet.
    static func looksBlank(words: Int, voicedSeconds: Double) -> Bool {
        voicedSeconds >= 1.5 && Double(words) < voicedSeconds / 4
    }

    /// Where a blank window is decoded again, at most `maxRetries` times: a cut 0.2–0.3 s away decodes where the first
    /// didn't. Earlier first, so the extra audio is the pause or words already kept; a live decode opens on its left
    /// context at sample 0, so it can only move later.
    static let retryShiftSeconds: [Double] = [-0.24, 0.24, -0.48, 0.48, 0.72]
    static let maxRetries = 3

    private static func speechRegions(levels: [Float], ceiling: Float?, layout: Layout) -> [Range<Int>] {
        guard let ceiling else { return [0..<levels.count] }
        let minPause = Int(layout.minPauseSeconds / frameSeconds)
        var regions: [Range<Int>] = []
        var open: Int?
        var frame = 0
        while frame < levels.count {
            guard levels[frame] <= ceiling else {
                if open == nil { open = frame }
                frame += 1
                continue
            }
            var end = frame
            while end < levels.count, levels[end] <= ceiling { end += 1 }
            let isPause = end - frame >= minPause || frame == 0 || end == levels.count
            if isPause, let start = open {
                regions.append(start..<frame)
                open = nil
            }
            frame = end
        }
        if let start = open { regions.append(start..<levels.count) }
        return regions
    }

    private static func smoothed(_ levels: [Float]) -> [Float] {
        levels.indices.map { index in
            let window = levels[max(0, index - 2)..<min(levels.count, index + 3)]
            return window.reduce(0, +) / Float(window.count)
        }
    }

    private static func deepestFrame(in range: Range<Int>, of levels: [Float]) -> Int {
        let clamped = range.clamped(to: 0..<levels.count)
        guard var best = clamped.last else { return range.upperBound }
        for frame in clamped where levels[frame] < levels[best] { best = frame }
        return best
    }
}

extension ParakeetWindows {
    typealias Read = @Sendable (_ start: Int, _ count: Int) throws -> [Float]
    /// Decodes one window's samples on the given worker; token times are relative to the samples.
    typealias Decode = @Sendable (_ worker: Int, _ samples: [Float]) async throws -> [TokenTiming]

    /// Decodes every planned window, `workers` at a time, and joins their tokens in file time.
    static func decode(
        sampleCount: Int,
        levels: [Float],
        workers: Int,
        read: @escaping Read,
        decode: @escaping Decode,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> [TokenTiming] {
        let windows = plan(levels: levels, sampleCount: sampleCount)
        // A live decode can hold only the first frames of a word after silence, too short to plan a window over.
        guard !windows.isEmpty else { return [] }
        let ceiling = pauseCeiling(levels)
        func job(_ index: Int, on worker: Int) -> @Sendable () async throws -> (Int, Int, [TokenTiming]) {
            let window = windows[index]
            let voiced = voicedSeconds(in: window, levels: levels, ceiling: ceiling)
            return {
                let tokens = try await decodeWindow(window, voiced: voiced, worker: worker, read: read, decode: decode)
                let kept = try isStrayReply(tokens, samples: { try read(window.start, window.end - window.start) }) ? [] : tokens
                return (index, worker, kept)
            }
        }
        var decoded = [[TokenTiming]?](repeating: nil, count: windows.count)
        try await withThrowingTaskGroup(of: (Int, Int, [TokenTiming]).self) { group in
            var next = 0
            for worker in 0..<max(1, min(workers, windows.count)) {
                group.addTask(operation: job(next, on: worker))
                next += 1
            }
            var finished = 0
            while let (index, worker, tokens) = try await group.next() {
                decoded[index] = tokens
                let before = finished
                while finished < windows.count, decoded[finished] != nil { finished += 1 }
                if finished > before { onProgress?(Double(windows[finished - 1].end) / Double(sampleRate)) }
                guard next < windows.count else { continue }
                try Task.checkCancellation()
                group.addTask(operation: job(next, on: worker))
                next += 1
            }
        }
        return decoded.flatMap { $0 ?? [] }
    }

    private static func decodeWindow(
        _ window: Window, voiced: Double, worker: Int, read: Read, decode: Decode
    ) async throws -> [TokenTiming] {
        func span(from start: Int) async throws -> [TokenTiming] {
            let offset = Double(start) / Double(sampleRate)
            return try await decode(worker, read(start, window.end - start)).map { $0.shifted(by: offset) }
        }
        var best = try await span(from: window.start)
        guard looksBlank(words: wordCount(best), voicedSeconds: voiced) else { return best }
        var tried: Set<Int> = [window.start]
        let latest = window.end - Layout.standard.minWindowSamples
        for shift in retryShiftSeconds where tried.count <= maxRetries {
            let start = min(max(0, window.start + Int(shift * Double(sampleRate))), latest)
            guard tried.insert(start).inserted else { continue }
            try Task.checkCancellation()
            let retry = try await span(from: start).keptFrom(Double(window.start) / Double(sampleRate))
            if retry.count > best.count { best = retry }
            if !looksBlank(words: wordCount(best), voicedSeconds: voiced) { break }
        }
        return best
    }

    static func wordCount(_ tokens: [TokenTiming]) -> Int {
        tokens.count { $0.startsWord }
    }

    /// The replies Parakeet writes over a knock or a chair that lasts as long as a word.
    static let strayReplies: Set<String> = ["yeah", "okay", "thank you", "mm hmm", "hmm", "oh"]
    /// A reply someone said is voiced, or, through a laptop's speaker where the pitch is lost, decoded with confidence:
    /// on phone memos the said ones read 0.82 to 0.93, those over knocks and chairs 0.3 to 0.7.
    static let leastReplyConfidence: Float = 0.7
    /// Seconds of pitched frames (`PitchedVoice`) a window holds at least when someone speaks in it.
    static let leastVoicedSeconds = 0.05

    /// Whether a window decoded to nothing but a stock reply, unsure of it, over sound with no pitch in it.
    static func isStrayReply(_ tokens: [TokenTiming], samples: () throws -> [Float]) rethrows -> Bool {
        let words = tokens.map(\.token).joined().lowercased().split { !$0.isLetter }.joined(separator: " ")
        guard strayReplies.contains(words) else { return false }
        let confidence = tokens.reduce(0) { $0 + $1.confidence } / Float(tokens.count)
        guard confidence < leastReplyConfidence else { return false }
        let voiced = PitchedVoice.voicedFrames(in: try samples()[...], sampleRate: Double(sampleRate)).count { $0 }
        return Double(voiced) * PitchedVoice.hopSeconds < leastVoicedSeconds
    }
}

extension TokenTiming {
    var startsWord: Bool { token.first?.isWhitespace ?? false }

    func shifted(by seconds: Double) -> TokenTiming {
        TokenTiming(
            token: token, tokenId: tokenId, startTime: startTime + seconds, endTime: endTime + seconds,
            confidence: confidence
        )
    }
}

extension [TokenTiming] {
    /// The tokens from the first word that starts at `seconds` on, so a decode begun earlier adds no word twice.
    func keptFrom(_ seconds: Double) -> [TokenTiming] {
        Array(drop { !($0.startsWord && $0.startTime >= seconds - ParakeetWindows.frameSeconds * 2) })
    }
}
