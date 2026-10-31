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
    static func dropped(from segments: [TranscriptSegment], probe: SegmentEnergyProbe, duration: Double?) -> [TranscriptSegment] {
        guard let floor = SilentRepetitions.floor(forWindows: probe.windowEnergies()) else { return segments }
        var closing: Set<Int> = []
        for index in chronologicalOrder(segments).reversed() {
            guard isInventedClosing(segments[index], probe: probe, floor: floor, duration: duration) else { break }
            closing.insert(index)
        }
        guard !closing.isEmpty else { return segments }
        ParolaLog.info(.engineWhisperKit, "dropped closing lines nobody said", [.count: .int(closing.count)])
        return segments.enumerated().filter { !closing.contains($0.offset) }.map(\.element)
    }

    /// A short phrase claiming everything left of the recording comes from a decode that never found a word to time.
    private static func isInventedClosing(
        _ segment: TranscriptSegment, probe: SegmentEnergyProbe, floor: Double, duration: Double?
    ) -> Bool {
        if let duration, segment.end >= duration - endTolerance,
           segment.end - segment.start > PaddedSegmentSpan.longestUnpaddedSpan,
           PaddedSegmentSpan.isPadding(segment.text) {
            return true
        }
        guard let energy = probe.energy(from: segment.start, to: segment.end) else { return false }
        return energy < floor * silentShareOfFloor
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
