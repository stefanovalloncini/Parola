import AVFoundation

/// Mixes an input of several channels to one: the mean of the channels that carry sound, or of all of them when none does.
/// A channel joins above −50 dBFS and leaves below −60 dBFS on a running level, and each channel's share moves to its new value
/// over a few milliseconds, so a channel hovering at the floor never makes the mix jump. One per engine.
// @unchecked Sendable: its state is touched only from its engine's tap block, which the audio engine calls one buffer at a time.
final class ChannelMixer: @unchecked Sendable {
    static let joinLevel: Float = 0.003_16
    static let leaveLevel: Float = 0.001
    /// How far a channel's running level moves toward the newest buffer's.
    static let smoothing: Float = 0.3
    static let rampSeconds = 0.005

    private let mono: AVAudioFormat
    private let rampFrames: Int
    private var level: [Float]
    private var active: [Bool]
    private var share: [Float]?

    init(channels: Int, sampleRate: Double, into mono: AVAudioFormat) {
        self.mono = mono
        rampFrames = max(1, Int(sampleRate * Self.rampSeconds))
        level = Array(repeating: 0, count: channels)
        active = Array(repeating: false, count: channels)
    }

    func mix(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard
            buffer.frameLength > 0,
            let src = buffer.floatChannelData,
            let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
            let dst = out.floatChannelData?[0]
        else { return nil }
        out.frameLength = buffer.frameLength
        let frames = Int(buffer.frameLength)
        let channels = min(Int(buffer.format.channelCount), level.count)
        for channel in 0..<channels {
            var energy: Float = 0
            for frame in 0..<frames { energy += src[channel][frame] * src[channel][frame] }
            let rms = (energy / Float(frames)).squareRoot()
            level[channel] = share == nil ? rms : level[channel] + Self.smoothing * (rms - level[channel])
            active[channel] = active[channel] ? level[channel] >= Self.leaveLevel : level[channel] > Self.joinLevel
        }
        let carrying = active.prefix(channels).filter { $0 }.count
        let target: [Float] = (0..<channels).map { channel in
            carrying == 0 ? 1 / Float(channels) : (active[channel] ? 1 / Float(carrying) : 0)
        }
        let from = share ?? target
        for frame in 0..<frames {
            let progress = frame < rampFrames ? Float(frame + 1) / Float(rampFrames) : 1
            var sum: Float = 0
            for channel in 0..<channels {
                sum += (from[channel] + (target[channel] - from[channel]) * progress) * src[channel][frame]
            }
            dst[frame] = min(1, max(-1, sum))
        }
        share = target
        return out
    }
}
