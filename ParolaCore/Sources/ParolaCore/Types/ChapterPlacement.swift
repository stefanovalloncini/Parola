import Foundation

public extension Transcript {
    /// The chapters the transcript is read by: its own list, or for a bundle written before chapters had a place of their own, its summary's.
    var chapterList: [Chapter] {
        (chapters ?? summary?.chapters ?? []).sorted { $0.start < $1.start }
    }
}

/// Where chapter headings sit among a transcript's lines.
public enum ChapterPlacement {
    /// The ids of the chapters each segment opens, keyed by segment id. A chapter opens at the segment that holds its
    /// start, else the first one after it; blank segments are never picked, and a chapter past the last line goes nowhere.
    public static func openings(chapters: [Chapter], segments: [TranscriptSegment]) -> [TranscriptSegment.ID: [Chapter.ID]] {
        guard !chapters.isEmpty else { return [:] }
        let spoken = segments.droppingBlankText()
        guard !spoken.isEmpty else { return [:] }
        var openings: [TranscriptSegment.ID: [Chapter.ID]] = [:]
        for chapter in chapters.sorted(by: { $0.start < $1.start }) {
            guard let index = segmentIndex(for: chapter.start, in: spoken) else { continue }
            openings[spoken[index].id, default: []].append(chapter.id)
        }
        return openings
    }

    /// The first segment whose end is past `time`, by binary search over segments in time order.
    static func segmentIndex(for time: Double, in segments: [TranscriptSegment]) -> Int? {
        var low = 0
        var high = segments.count
        while low < high {
            let mid = (low + high) / 2
            if segments[mid].end <= time { low = mid + 1 } else { high = mid }
        }
        return low < segments.count ? low : nil
    }
}
