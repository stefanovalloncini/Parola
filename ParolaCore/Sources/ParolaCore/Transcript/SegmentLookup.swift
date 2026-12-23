import Foundation

public extension Array where Element == TranscriptSegment {
    /// Binary-search for the segment whose `[start, end]` range covers `time`. Assumes segments are sorted by `start`; where
    /// they overlap, as two people talking at once leave them, a miss walks back to the latest-starting one that covers it.
    func binarySearchSegmentIndex(coveringTime time: Double) -> Int? {
        if let index = disjointSearch(coveringTime: time) { return index }
        // A long turn can cover `time` behind shorter lines that start inside it; 32 back keeps a lookup in a gap cheap.
        var index = firstIndex(startingAfter: time)
        for _ in 0..<32 where index > 0 {
            index -= 1
            if self[index].end >= time { return index }
        }
        return nil
    }

    private func disjointSearch(coveringTime time: Double) -> Int? {
        var lo = 0
        var hi = count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let segment = self[mid]
            if time < segment.start {
                hi = mid - 1
            } else if time > segment.end {
                lo = mid + 1
            } else {
                return mid
            }
        }
        return nil
    }

    /// The first segment whose `start` is greater than `time`, or `count`.
    private func firstIndex(startingAfter time: Double) -> Int {
        var lo = 0
        var hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if self[mid].start > time {
                hi = mid
            } else {
                lo = mid + 1
            }
        }
        return lo
    }
}
