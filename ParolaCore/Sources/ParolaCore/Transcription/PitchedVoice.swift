import Accelerate
import Foundation

/// A voice repeats itself at its pitch, 80 to 400 times a second; room tone, knocks and handling noise don't. A frame is
/// voiced when, in the band a voice's pitch and first harmonics sit in, it matches itself one period later.
enum PitchedVoice {
    static let lowestPitch = 80.0
    static let highestPitch = 400.0
    /// Hertz: above mains hum and rumble, below where the first harmonics end.
    static let lowCut = 130.0
    static let highCut = 1000.0
    /// The rate frames are read at, near enough: the band ends well under its half.
    static let analysisRate = 8000.0
    static let frameSeconds = 0.03
    static let hopSeconds = 0.01
    /// A frame matching itself this well one period on is voiced; band-limited noise stays under 0.5.
    static let minimumCorrelation: Float = 0.7
    /// Of a stretch's most voiced second: talk fills 0.4 or more of it, a phone memo's room noise 0.2 at most.
    static let talkingShare = 0.3
    /// Seconds of voiced frames in a stretch of talk: a sentence holds one and a half, a room's noise less than one.
    static let talkingSeconds = 1.0

    /// Whether someone talks in the stretch, as against a room's hiss, knocks and handling noise.
    static func holdsVoice(_ samples: ArraySlice<Float>, sampleRate: Double) -> Bool {
        let frames = voicedFrames(in: samples, sampleRate: sampleRate)
        return Double(frames.count(where: { $0 })) * hopSeconds >= talkingSeconds
            && (mostVoicedShare(of: frames) ?? 0) >= talkingShare
    }

    /// Whether each frame, one per `hopSeconds`, is voiced.
    static func voicedFrames(in samples: ArraySlice<Float>, sampleRate: Double) -> [Bool] {
        guard sampleRate >= 2 * highCut, !samples.isEmpty else { return [] }
        let step = max(1, Int(sampleRate / analysisRate))
        let rate = sampleRate / Double(step)
        let band = bandPassed(Array(samples), sampleRate: sampleRate)
        let x = step == 1 ? band : stride(from: 0, to: band.count, by: step).map { band[$0] }
        let length = Int(frameSeconds * rate), hop = max(1, Int(hopSeconds * rate))
        let shortest = Int((rate / highestPitch).rounded(.down)), longest = Int((rate / lowestPitch).rounded(.up))
        guard length > 0, x.count >= length + longest else { return [] }
        var squares = [Double](repeating: 0, count: x.count + 1)
        for index in x.indices { squares[index + 1] = squares[index] + Double(x[index] * x[index]) }
        let energy = { (start: Int) in squares[start + length] - squares[start] }
        return x.withUnsafeBufferPointer { buffer in
            stride(from: 0, through: x.count - length - longest, by: hop).map { start in
                let own = energy(start)
                guard own > 1e-10 else { return false }
                var best: Float = 0
                for lag in shortest...longest {
                    let other = energy(start + lag)
                    guard other > 1e-10 else { continue }
                    var dot: Float = 0
                    vDSP_dotpr(buffer.baseAddress! + start, 1, buffer.baseAddress! + start + lag, 1, &dot, vDSP_Length(length))
                    best = max(best, dot / Float((own * other).squareRoot()))
                }
                return best >= minimumCorrelation
            }
        }
    }

    /// The share of voiced frames in the most voiced `seconds` of the stretch, or in all of it when it is shorter: a word
    /// said in a long line's span fills its second, while noise scatters a few voiced frames over all of it.
    static func mostVoicedShare(in samples: ArraySlice<Float>, sampleRate: Double, over seconds: Double = 1) -> Double? {
        mostVoicedShare(of: voicedFrames(in: samples, sampleRate: sampleRate), over: seconds)
    }

    private static func mostVoicedShare(of frames: [Bool], over seconds: Double = 1) -> Double? {
        guard !frames.isEmpty else { return nil }
        let width = min(frames.count, max(1, Int(seconds / hopSeconds)))
        var count = frames[..<width].count(where: { $0 }), most = count
        for index in width..<frames.count {
            count += (frames[index] ? 1 : 0) - (frames[index - width] ? 1 : 0)
            most = max(most, count)
        }
        return Double(most) / Double(width)
    }

    /// Two second-order sections each side: Butterworth high-pass at `lowCut`, low-pass at `highCut`.
    static func bandPassed(_ samples: [Float], sampleRate: Double) -> [Float] {
        let qualities = [0.5412, 1.3066]
        let sections = qualities.map { section(highPass: true, cutoff: lowCut, quality: $0, sampleRate: sampleRate) }
            + qualities.map { section(highPass: false, cutoff: highCut, quality: $0, sampleRate: sampleRate) }
        guard var filter = vDSP.Biquad(
            coefficients: sections.flatMap { $0 }, channelCount: 1, sectionCount: vDSP_Length(sections.count), ofType: Float.self
        ) else { return samples }
        return filter.apply(input: samples)
    }

    private static func section(highPass: Bool, cutoff: Double, quality: Double, sampleRate: Double) -> [Double] {
        let w = 2 * Double.pi * cutoff / sampleRate, alpha = sin(w) / (2 * quality), c = cos(w)
        let a0 = 1 + alpha
        let b0 = (highPass ? (1 + c) : (1 - c)) / 2
        let b1 = highPass ? -(1 + c) : (1 - c)
        return [b0 / a0, b1 / a0, b0 / a0, -2 * c / a0, (1 - alpha) / a0]
    }
}
