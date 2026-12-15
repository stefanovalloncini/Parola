import Foundation

/// How Whisper decodes a recording. The standard values are the ones every run used before they could be chosen;
/// other engines ignore them.
public struct WhisperDecoding: Sendable, Equatable, Codable {
    /// Cuts a long recording where a voice detector hears pauses and decodes the pieces side by side. Off, Whisper
    /// reads it in 30-second windows one after another. A live decode never cuts, so it ignores this.
    public var chunksAtPauses: Bool
    /// The temperature each window is first decoded at, from 0 through 1: at 0 Whisper takes the likeliest word every
    /// time. A window that comes out repetitive or unsure is decoded again 0.2 warmer, up to 1.
    public var temperature: Double
    /// How many of the likeliest words a decode above temperature 0 picks among, the retries included.
    public var samplingCandidates: Int

    public init(chunksAtPauses: Bool = true, temperature: Double = 0, samplingCandidates: Int = 5) {
        self.chunksAtPauses = chunksAtPauses
        self.temperature = min(max(temperature, 0), 1)
        self.samplingCandidates = min(max(samplingCandidates, 1), Self.maximumSamplingCandidates)
    }

    public static let standard = WhisperDecoding()
    static let maximumSamplingCandidates = 50

    /// The retries a window gets when each one is `step` warmer than the last and none goes past 1.
    func retries(rising step: Double) -> Int {
        guard step > 0 else { return 0 }
        return max(0, Int(((1 - temperature) / step + 0.001).rounded(.down)))
    }
}
