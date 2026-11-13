import Foundation

/// Where a meeting's mono mix keeps your microphone. Through the speakers the mic also hears the call a moment late, and
/// that second copy in the mix costs the engine words; so the mic is shut wherever it holds no more than that echo, and
/// open a little before and after wherever it holds you.
struct MicGate {
    /// How many 50 ms windows share one echo estimate: ten seconds.
    static let block = 200
    /// Windows the mic opens ahead of your voice, so a word's first sound is kept.
    static let lead = 2
    /// Windows it stays open after, through the gaps between your words.
    static let hold = 6
    /// How long the mic takes to fade in or out, so a cut never clicks.
    static let fade: TimeInterval = 0.01

    /// Per 50 ms window, whether the mic is in the mix.
    let open: [Bool]

    /// Nil when no stretch of the take has an echo, as with headphones: the mix keeps the mic everywhere, as recorded.
    init?(levels: SideLevels) {
        let count = min(levels.mac.count, levels.mic.count)
        let floor = pow(10, SpeakerSideAttribution.floor / 10)
        var voiced = [Bool](repeating: true, count: count)
        var echoed = false
        for start in stride(from: 0, to: count, by: Self.block) {
            let end = min(count, start + Self.block)
            let lower = max(0, min((start + end - SideLevels.echoContext) / 2, count - SideLevels.echoContext))
            let context = lower..<min(count, lower + SideLevels.echoContext)
            let echo = SpeakerEcho(mac: levels.mac[context], mic: levels.mic[context])
            guard echo != .none else { continue }
            echoed = true
            for window in start..<end {
                voiced[window] = levels.mic[window] - echo.meanSquare(at: window, in: levels.mac) >= floor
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

    /// The mic's gain for `count` frames from `first`, at `sampleRate`: one where it's open and zero where it's shut, with a
    /// fade where that changes.
    func gains(from first: Int, count: Int, sampleRate: Double) -> [Float] {
        let windowFrames = SideLevels.windowFrames(at: sampleRate)
        let fadeFrames = max(1, Int(sampleRate * Self.fade))
        func state(_ window: Int) -> Float {
            open.isEmpty ? 1 : (open[min(window, open.count - 1)] ? 1 : 0)
        }
        return (first..<(first + count)).map { frame in
            let window = frame / windowFrames
            let target = state(window)
            let into = frame - window * windowFrames
            guard window > 0, into < fadeFrames else { return target }
            let before = state(window - 1)
            return before + (target - before) * Float(into + 1) / Float(fadeFrames)
        }
    }
}
