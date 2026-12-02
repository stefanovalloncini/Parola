import Foundation
import Testing
@testable import ParolaCore

/// A phone memo's room as the tests hear it: talk is vowels at a speaker's pitch, the room is hiss with a knock now and then.
enum SyntheticRoom {
    static let rate = 16_000.0

    /// A voice at `pitch` with its first harmonics, gliding a few hertz: syllables of a quarter second that swell and fade,
    /// each followed by a breath of 0.15 s.
    static func talk(seconds: Double, pitch: Double = 140, level: Float = 0.1, rate: Double = rate) -> [Float] {
        let syllable = 0.25, breath = 0.15
        var phase = 0.0
        return (0..<Int(seconds * rate)).map { index in
            let time = Double(index) / rate
            let glide = pitch * (1 + 0.05 * sin(2 * Double.pi * 3 * time))
            phase += 2 * Double.pi * glide / rate
            let within = time.truncatingRemainder(dividingBy: syllable + breath)
            guard within < syllable else { return 0 }
            let voice = (1...6).reduce(0.0) { $0 + sin(Double($1) * phase) / Double($1) }
            return level * Float(voice * sin(Double.pi * within / syllable) / 2)
        }
    }

    /// Hiss at `level`, and every `rustleEvery` seconds 0.3 s of handling noise eight times as loud: loud and long enough
    /// for a loudness test to take it for a word.
    static func room(seconds: Double, level: Float = 0.003, rustleEvery: Double? = 1.5, seed: UInt64 = 7, rate: Double = rate) -> [Float] {
        var random = SplitMix64(seed: seed)
        let every = rustleEvery.map { Int($0 * rate) }, length = Int(0.3 * rate)
        return (0..<Int(seconds * rate)).map { index in
            let hiss = Float.random(in: -1...1, using: &random) * level
            guard let every, index % every >= every - length else { return hiss }
            return hiss * 8
        }
    }

    static func mixed(_ layers: [Float]...) -> [Float] {
        let count = layers.map(\.count).max() ?? 0
        return (0..<count).map { index in layers.reduce(Float(0)) { $0 + (index < $1.count ? $1[index] : 0) } }
    }
}

@Suite("Pitched voice")
struct PitchedVoiceTests {
    private func share(_ samples: [Float], rate: Double = SyntheticRoom.rate) -> Double {
        let frames = PitchedVoice.voicedFrames(in: samples[...], sampleRate: rate)
        return Double(frames.filter { $0 }.count) / Double(max(1, frames.count))
    }

    @Test("talk reads as voiced at any common rate, over a quiet room too")
    func talkIsVoiced() {
        #expect(share(SyntheticRoom.talk(seconds: 2)) > 0.4)
        #expect(share(SyntheticRoom.talk(seconds: 2, pitch: 220, rate: 48_000), rate: 48_000) > 0.4)
        #expect(share(SyntheticRoom.mixed(SyntheticRoom.talk(seconds: 2), SyntheticRoom.room(seconds: 2))) > 0.4)
    }

    @Test("hiss, handling noise, hum and digital silence don't")
    func roomIsNotVoiced() {
        #expect(share(SyntheticRoom.room(seconds: 3)) < 0.02)
        #expect(share(SyntheticRoom.room(seconds: 3, rate: 48_000), rate: 48_000) < 0.02)
        let hum = (0..<48_000).map { Float(0.05 * sin(2 * Double.pi * 50 * Double($0) / SyntheticRoom.rate)) }
        #expect(share(SyntheticRoom.mixed(hum, SyntheticRoom.room(seconds: 3))) < 0.02)
        #expect(share([Float](repeating: 0, count: 32_000)) == 0)
    }

    @Test("talk holds a voice; a room doesn't, nor does a word's worth of voice closing a long stretch of it")
    func holdsVoice() {
        let talk = SyntheticRoom.mixed(SyntheticRoom.talk(seconds: 3), SyntheticRoom.room(seconds: 3))
        #expect(PitchedVoice.holdsVoice(talk[...], sampleRate: SyntheticRoom.rate))
        #expect(!PitchedVoice.holdsVoice(SyntheticRoom.room(seconds: 18)[...], sampleRate: SyntheticRoom.rate))
        let onset = SyntheticRoom.room(seconds: 17) + SyntheticRoom.mixed(SyntheticRoom.talk(seconds: 1), SyntheticRoom.room(seconds: 1, seed: 3))
        #expect(!PitchedVoice.holdsVoice(onset[...], sampleRate: SyntheticRoom.rate))
    }
}
