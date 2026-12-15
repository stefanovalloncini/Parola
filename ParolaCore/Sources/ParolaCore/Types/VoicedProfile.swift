import Accelerate
import Foundation

/// Where a recording holds voice. Decoding spends its time there, so a long silent opening takes little of a run: progress
/// weighed by it tells how much work is behind and how much is left, where position alone would count an hour of silence in full.
public struct VoicedProfile: Sendable, Equatable, Codable {
    /// Seconds each bucket covers.
    public static let bucketSeconds = 0.5
    /// What a second of silence costs next to a second of voice; the bench decoded a silent hour at about twice a lecture's speed.
    static let silentWeight = 0.4
    /// A bucket is voiced when it comes within this many dB of the recording's speech level.
    static let voicedReach: Float = 20
    static let speechPercentile = 0.9
    static let minimumLevel: Float = 0.0005

    private let cumulative: [Double]

    init(voiced: [Bool]) {
        var total = 0.0
        cumulative = voiced.map { isVoiced in
            total += isVoiced ? 1 : Self.silentWeight
            return total
        }
    }

    public init(samples: [Float], sampleRate: Double) {
        let bucket = max(1, Int(Self.bucketSeconds * sampleRate))
        var levels: [Float] = []
        levels.reserveCapacity(samples.count / bucket + 1)
        samples.withUnsafeBufferPointer { all in
            var start = 0
            while start < all.count {
                var level: Float = 0
                vDSP_rmsqv(all.baseAddress! + start, 1, &level, vDSP_Length(min(bucket, all.count - start)))
                levels.append(level)
                start += bucket
            }
        }
        self.init(levels: levels)
    }

    init(levels: [Float]) {
        let speech = levels.isEmpty ? 0 : levels.sorted()[min(levels.count - 1, Int(Double(levels.count) * Self.speechPercentile))]
        guard speech >= Self.minimumLevel else {
            self.init(voiced: levels.map { _ in true })
            return
        }
        let floor = max(Self.minimumLevel, speech * powf(10, -Self.voicedReach / 20))
        self.init(voiced: levels.map { $0 >= floor })
    }

    /// 0 to 1: the share of the recording's work that lies before `seconds`.
    public func fraction(atSeconds seconds: Double) -> Double {
        guard let total = cumulative.last, total > 0 else { return 0 }
        let position = max(0, seconds) / Self.bucketSeconds
        let index = Int(position)
        guard index < cumulative.count else { return 1 }
        let before = index == 0 ? 0 : cumulative[index - 1]
        let inside = (cumulative[index] - before) * (position - Double(index))
        return min(1, (before + inside) / total)
    }
}
