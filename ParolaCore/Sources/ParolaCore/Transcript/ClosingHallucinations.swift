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

    /// The sign-offs Whisper closes a decode window with when the window ends in a pause, wherever that is in the file.
    static let stockLines: Set<String> = Set([
        "Thank you.", "Thank you very much.", "Thanks for watching!", "Thank you for watching.", "Thanks for listening.",
        "You", "Bye.", "Grazie.", "Grazie a tutti.", "Grazie mille.", "Grazie per la visione.", "Grazie per l'ascolto.",
        "Gracias.", "Merci.", "Danke.",
    ].map(SilentRepetitions.normalized))

    /// A line someone said runs straight into the next one; a window's sign-off is followed by a pause or a new decode.
    static let continuationTolerance = 0.05

    /// A stock line over silence anywhere in the file, measured over its own stretch: no further than the next line's start.
    /// One with no duration had no word heard by the alignment (`WhisperChunks.placingSignOffs`).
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
            guard let floor else { continue }
            let next = order[(position + 1)...].lazy.map { segments[$0] }.first { $0.start > segment.start }
            if let next, abs(next.start - segment.end) <= continuationTolerance { continue }
            let end = min(PaddedSegmentSpan.clamped(segment).end, next?.start ?? .infinity)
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
