import Accelerate
import Foundation

/// Where a meeting's mono mix keeps your microphone. Through the speakers the mic also hears the call a moment late, and
/// that second copy in the mix costs the engine words; so the mic is turned well down wherever it holds no more than that
/// echo, and stays up a little before and after wherever it holds you.
struct MicGate {
    /// How many 50 ms windows share one echo estimate: ten seconds.
    static let block = 200
    /// How far over its typical level, in decibels, one window's echo may run: further than a segment's, as a window's level
    /// jumps more.
    static let headroom: Double = 6
    /// How much of an echo's level the room still holds one window later.
    static let reverb = pow(10, -8.0 / 10)
    /// Windows the mic comes up ahead of your voice, so a word's first sound is kept.
    static let lead = 2
    /// Windows it stays up after, through the gaps between your words.
    static let hold = 6
    /// The mic's gain where it only echoes the call: low enough that the copy no longer counts, and not silent, so a voice
    /// the levels missed is still there.
    static let ducked = Float(pow(10, -15.0 / 20))
    /// How long the mic takes to come up or go down, so a change never clicks.
    static let fade: TimeInterval = 0.01

    /// Per 50 ms window, whether the mic is up in the mix.
    let open: [Bool]

    /// Nil when no stretch of the take has an echo, as with headphones: the mix keeps the mic everywhere, as recorded.
    init?(levels: SideLevels) {
        let count = min(levels.mac.count, levels.mic.count)
        let floor = pow(10, SpeakerSideAttribution.floor / 10)
        let margin = pow(10, Self.headroom / 10)
        var voiced = [Bool](repeating: true, count: count)
        var echoed = false
        var tail = 0.0
        for start in stride(from: 0, to: count, by: Self.block) {
            let end = min(count, start + Self.block)
            let lower = max(0, min((start + end - SideLevels.echoContext) / 2, count - SideLevels.echoContext))
            let context = lower..<min(count, lower + SideLevels.echoContext)
            let echo = SpeakerEcho(mac: levels.mac[context], mic: levels.mic[context])
            guard echo != .none else {
                tail = 0
                continue
            }
            echoed = true
            for window in start..<end {
                tail = max(echo.loudestSource(of: window, in: levels.mac), tail * Self.reverb)
                voiced[window] = levels.mic[window] - margin * echo.gain * tail >= floor
            }
        }
        guard echoed else { return nil }
        // A single window over the echo is a burst of it; your voice holds for two of any three.
        let heard = voiced.indices.map { window in
            voiced[max(0, window - 1)...min(count - 1, window + 1)].filter { $0 }.count >= 2
        }
        var open = [Bool](repeating: false, count: count)
        for window in heard.indices where heard[window] {
            for index in max(0, window - Self.lead)...min(count - 1, window + Self.hold) { open[index] = true }
        }
        self.open = open
    }

    /// The mic's gain for `count` frames from `first`, at `sampleRate`: one where it's up and `ducked` where it isn't, with a
    /// fade where that changes.
    func gains(from first: Int, count: Int, sampleRate: Double) -> [Float] {
        var gains = [Float](repeating: 1, count: count)
        guard !open.isEmpty, count > 0 else { return gains }
        let windowFrames = SideLevels.windowFrames(at: sampleRate)
        let fadeFrames = max(1, Int(sampleRate * Self.fade))
        func level(_ window: Int) -> Float {
            open[min(window, open.count - 1)] ? 1 : Self.ducked
        }
        gains.withUnsafeMutableBufferPointer { out in
            let end = first + count
            var frame = first
            while frame < end {
                let window = frame / windowFrames
                let windowStart = window * windowFrames
                let stop = min(end, windowStart + windowFrames)
                var target = level(window)
                vDSP_vfill(&target, out.baseAddress! + (frame - first), 1, vDSP_Length(stop - frame))
                let before = window > 0 ? level(window - 1) : target
                let into = frame - windowStart
                if before != target, into < fadeFrames {
                    let step = (target - before) / Float(fadeFrames)
                    var start = before + step * Float(into + 1)
                    var increment = step
                    let length = min(fadeFrames - into, stop - frame)
                    vDSP_vramp(&start, &increment, out.baseAddress! + (frame - first), 1, vDSP_Length(length))
                }
                frame = stop
            }
        }
        return gains
    }
}
