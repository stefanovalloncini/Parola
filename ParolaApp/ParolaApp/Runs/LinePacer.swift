import Foundation
import ParolaCore

/// Hands a run's lines on at an even pace: an engine decodes many windows side by side, so they arrive in bursts with nothing in between.
struct LinePacer {
    private var pending: [LiveLine] = []
    private var burstAt: Double?
    /// Seconds from one burst to the next, as this run has shown them.
    private var interval = 1.5
    private var rate = 0.0
    private var credit = 0.0
    private var tickedAt: Double?

    /// Lines closer together than this came out of the same burst.
    private static let sameBurst = 0.8
    /// The share of a gap the lines are spread over, so the last one is out before the next burst.
    private static let spread = 0.9

    var isEmpty: Bool { pending.isEmpty }

    mutating func arrived(_ lines: [LiveLine], at time: Double) {
        if pending.isEmpty { tickedAt = time }
        for line in lines {
            pending.insert(line, at: pending.partitionIndex { $0.start > line.start })
        }
        if let last = burstAt, time - last > Self.sameBurst { interval = (interval + (time - last)) / 2 }
        if burstAt.map({ time - $0 > Self.sameBurst }) ?? true { burstAt = time }
        rate = Double(pending.count) / max(0.4, interval * Self.spread)
    }

    /// The lines whose turn it is, in spoken order.
    mutating func due(at time: Double) -> [LiveLine] {
        guard !pending.isEmpty, let last = tickedAt else { return [] }
        credit += max(0, time - last) * rate
        tickedAt = time
        let count = min(pending.count, Int(credit))
        credit = pending.count == count ? 0 : credit - Double(count)
        defer { pending.removeFirst(count) }
        return Array(pending.prefix(count))
    }

    mutating func rest() -> [LiveLine] {
        defer { self = LinePacer() }
        return pending
    }
}

extension Array {
    /// The first index whose element meets `belongsAfter`, in an array sorted so that all after it do too.
    func partitionIndex(where belongsAfter: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if belongsAfter(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
