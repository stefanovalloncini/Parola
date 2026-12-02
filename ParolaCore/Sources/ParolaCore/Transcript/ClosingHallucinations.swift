import Foundation

/// Closing lines Whisper makes up over the audio left at the end; its no-speech probability is hard-coded to zero.
enum ClosingHallucinations {
    /// Of the silence floor: a made-up "Grazie." measured 0.29, the quietest real lecture line 0.60.
    static let silentShareOfFloor = 0.5
    static let minimumOverlapShare = 0.5
    static let endTolerance = 1.0

    /// Two decodes of one stretch both answer, and the later copy repeats the earlier one over the same time.
    static func droppingOverlappingRepeats(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        var kept: TranscriptSegment?
        var repeats: Set<Int> = []
        for index in chronologicalOrder(segments) {
            let segment = segments[index]
            if let earlier = kept, isOverlappingRepeat(segment, of: earlier) {
                repeats.insert(index)
            } else {
                kept = segment
            }
        }
        guard !repeats.isEmpty else { return segments }
        ParolaLog.info(.engineWhisperKit, "dropped lines repeated over the same time", [.count: .int(repeats.count)])
        return segments.enumerated().filter { !repeats.contains($0.offset) }.map(\.element)
    }

    /// A short line written again and again by one speaker, each copy starting where the last ended and lasting a second or
    /// so, is a decode looping over audio it didn't follow: a lesson's "Okay." came seven times, a second each, over a
    /// stretch of talk. Its first copy stays and takes the run's time. A word said again runs a third to half a second
    /// ("No. No. No."), two in a row are two answers as often as not, and a copy after a pause is said again.
    static func droppingLoopedRepeats(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        var out = segments
        var looped: Set<Int> = []
        var run: [Int] = []
        func close() {
            if run.count >= loopedCopies, let first = run.first, let last = run.last {
                looped.formUnion(run.dropFirst())
                out[first].end = max(out[first].end, segments[last].end)
            }
            run = []
        }
        func loops(_ segment: TranscriptSegment) -> Bool {
            PaddedSegmentSpan.isPadding(segment.text) && !SilentRepetitions.normalized(segment.text).isEmpty
                && segment.end - segment.start >= shortestLoopedCopy
        }
        for index in chronologicalOrder(segments) {
            let segment = segments[index]
            if let last = run.last.map({ segments[$0] }), loops(segment), segment.speaker == last.speaker,
               SilentRepetitions.normalized(segment.text) == SilentRepetitions.normalized(last.text),
               abs(segment.start - last.end) <= continuationTolerance {
                run.append(index)
                continue
            }
            close()
            if loops(segment) { run = [index] }
        }
        close()
        guard !looped.isEmpty else { return segments }
        ParolaLog.info(.engineWhisperKit, "dropped short lines a decode looped on", [.count: .int(looped.count)])
        return out.enumerated().filter { !looped.contains($0.offset) }.map(\.element)
    }

    /// Walks back from the end and stops at the first line that looks spoken, so nothing before the closing stretch is touched.
    /// A recording with no sound at all has no floor, and only the lines that claim no time or the padding are told apart.
    static func dropped(from segments: [TranscriptSegment], probe: SegmentEnergyProbe, duration: Double?) -> [TranscriptSegment] {
        let floor = SilentRepetitions.floor(forWindows: probe.windowEnergies())
        var closing: Set<Int> = []
        for index in chronologicalOrder(segments).reversed() {
            guard isInventedClosing(segments[index], probe: probe, floor: floor, duration: duration) else { break }
            closing.insert(index)
        }
        guard !closing.isEmpty else { return segments }
        ParolaLog.info(.engineWhisperKit, "dropped closing lines nobody said", [.count: .int(closing.count)])
        return segments.enumerated().filter { !closing.contains($0.offset) }.map(\.element)
    }

    /// The sign-offs Whisper closes a decode window with when the window ends in a pause, wherever that is in the file, and
    /// the video outros it writes over a short clip in a language it took the noise for. Each is weighed against the audio.
    static let stockLines: Set<String> = Set([
        "Thank you.", "Thank you very much.", "Thanks for watching!", "Thank you for watching.", "Thanks for listening.",
        "You", "Bye.", "Grazie.", "Grazie a tutti.", "Grazie mille.", "Grazie per la visione.", "Grazie per l'ascolto.",
        "Gracias.", "Merci.", "Danke.",
        "¡Gracias por ver!", "Gracias por ver el video.", "Merci d'avoir regardé.", "Vielen Dank fürs Zuschauen!",
        "Danke fürs Zuschauen!", "Obrigado por assistir!", "Спасибо за просмотр!", "Продолжение следует...",
        "ご視聴ありがとうございました", "チャンネル登録よろしくお願いします", "시청해주셔서 감사합니다", "谢谢观看", "اشتركوا في القناة",
        "شكرا للمشاهدة",
    ].map(SilentRepetitions.normalized))

    /// A line someone said runs straight into the next one. So does a window's sign-off, when WhisperKit starts the next
    /// window where it ended: that one is told apart by the voice under it.
    static let continuationTolerance = 0.05
    /// Of a sign-off's most voiced second (`PitchedVoice`): lines made up over a phone memo's room noise read under 0.1,
    /// said ones 0.2 and up. The lines between are kept.
    static let leastVoicedShare = 0.1
    /// Seconds either side of a sign-off its voice is looked for in: a short word can be timed a syllable off its sound.
    static let voiceReach = 0.5
    /// Short lines a decode loops on come back this many times or more, each starting where the last ended.
    static let loopedCopies = 3
    /// Seconds each looped copy lasts at least: the decoder's loops ran a second a copy, a word said again a third to a half.
    static let shortestLoopedCopy = 0.8

    /// A stock line over silence anywhere in the file, measured over its own stretch: no further than the next line's start.
    /// One with no duration had no word heard by the alignment (`WhisperChunks.placingSignOffs`), and one with no voice
    /// under it was made up over the room, however loud. A recording with no sound at all has no floor, and every one in it
    /// is over silence.
    static func droppedStockLines(from segments: [TranscriptSegment], probe: SegmentEnergyProbe) -> [TranscriptSegment] {
        guard segments.contains(where: { stockLines.contains(SilentRepetitions.normalized($0.text)) }) else { return segments }
        let floor = SilentRepetitions.floor(forWindows: probe.windowEnergies())
        let order = chronologicalOrder(segments)
        var stock: Set<Int> = []
        for (position, index) in order.enumerated() {
            let segment = segments[index]
            guard stockLines.contains(SilentRepetitions.normalized(segment.text)) else { continue }
            if segment.end <= segment.start {
                stock.insert(index)
                continue
            }
            guard let floor else {
                stock.insert(index)
                continue
            }
            let next = order[(position + 1)...].lazy.map { segments[$0] }.first { $0.start > segment.start }
            let spoken = PaddedSegmentSpan.clamped(segment).end
            let end = min(spoken, next?.start ?? .infinity)
            if let voiced = probe.voicedShare(from: segment.start - voiceReach, to: end + voiceReach), voiced < leastVoicedShare {
                stock.insert(index)
                continue
            }
            if let next, abs(next.start - spoken) <= continuationTolerance { continue }
            guard let energy = probe.energy(from: segment.start, to: end) else { continue }
            if energy >= floor * silentShareOfFloor, probe.hasVoice(from: segment.start, to: end) != false { continue }
            stock.insert(index)
        }
        guard !stock.isEmpty else { return segments }
        ParolaLog.info(.engineWhisperKit, "dropped sign-off lines over silence", [.count: .int(stock.count)])
        return segments.enumerated().filter { !stock.contains($0.offset) }.map(\.element)
    }

    /// A short phrase claiming everything left of the recording comes from a decode that never found a word to time.
    private static func isInventedClosing(
        _ segment: TranscriptSegment, probe: SegmentEnergyProbe, floor: Double?, duration: Double?
    ) -> Bool {
        if segment.end <= segment.start { return true }
        if let duration, segment.end >= duration - endTolerance,
           segment.end - segment.start > PaddedSegmentSpan.longestUnpaddedSpan,
           PaddedSegmentSpan.isPadding(segment.text) {
            return true
        }
        guard let floor, let energy = probe.energy(from: segment.start, to: segment.end) else { return false }
        if energy < floor * silentShareOfFloor { return true }
        return isStockLine(segment) && probe.hasVoice(from: segment.start, to: segment.end) == false
    }

    private static func isStockLine(_ segment: TranscriptSegment) -> Bool {
        stockLines.contains(SilentRepetitions.normalized(segment.text))
    }

    private static func isOverlappingRepeat(_ segment: TranscriptSegment, of earlier: TranscriptSegment) -> Bool {
        let key = SilentRepetitions.normalized(segment.text)
        guard !key.isEmpty, key == SilentRepetitions.normalized(earlier.text) else { return false }
        let shorter = min(segment.end - segment.start, earlier.end - earlier.start)
        let overlap = min(segment.end, earlier.end) - max(segment.start, earlier.start)
        return shorter > 0 && overlap >= shorter * minimumOverlapShare
    }

    private static func chronologicalOrder(_ segments: [TranscriptSegment]) -> [Int] {
        segments.indices.sorted { lhs, rhs in
            segments[lhs].start == segments[rhs].start ? lhs < rhs : segments[lhs].start < segments[rhs].start
        }
    }
}
