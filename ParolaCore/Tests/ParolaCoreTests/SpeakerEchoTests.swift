import Foundation
import Testing
import ParolaTestSupport
@testable import ParolaCore

private let rate = 16_000.0

/// A voice stand-in: a tone in syllables of random length and loudness, with pauses between them.
private func voice(seconds: Double, hz: Double, amplitude: Float, seed: UInt64) -> [Float] {
    var random = SplitMix64(seed: seed)
    let count = Int(seconds * rate)
    var samples: [Float] = []
    while samples.count < count {
        let start = samples.count
        let loudness = amplitude * Float.random(in: 0.3...1, using: &random)
        let syllable = Int(Double.random(in: 0.08...0.3, using: &random) * rate)
        samples += (0..<syllable).map { loudness * Float(sin(2 * .pi * hz * Double(start + $0) / rate)) }
        samples += [Float](repeating: 0, count: Int(Double.random(in: 0.04...0.2, using: &random) * rate))
    }
    return Array(samples.prefix(count))
}

private func silence(seconds: Double) -> [Float] {
    [Float](repeating: 0, count: Int(seconds * rate))
}

/// What the mic hears of `samples` through the speakers: later by `delay`, louder or quieter by `decibels`.
private func echo(of samples: [Float], delay: Double, decibels: Float) -> [Float] {
    let gain = pow(10, decibels / 20)
    return Array((silence(seconds: delay) + samples.map { $0 * gain }).prefix(samples.count))
}

private func roomNoise(count: Int, seed: UInt64) -> [Float] {
    var random = SplitMix64(seed: seed)
    return (0..<count).map { _ in Float.random(in: -0.001...0.001, using: &random) }
}

private func adding(_ tracks: [Float]...) -> [Float] {
    let count = tracks.map(\.count).max() ?? 0
    return (0..<count).map { index in tracks.reduce(0) { $0 + (index < $1.count ? $1[index] : 0) } }
}

private func withTake<T>(mac: [Float], mic: [Float], _ body: (URL) throws -> T) throws -> T {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-test-echo-\(UUID().uuidString).wav")
    try TestAudio.write(channels: [mac, mic], sampleRate: rate, to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    return try body(url)
}

private func segments(_ spans: [(Double, Double)]) -> [TranscriptSegment] {
    spans.enumerated().map { TranscriptSegment(id: $0.offset, start: $0.element.0, end: $0.element.1, text: "line \($0.offset)", speaker: "Speaker 1") }
}

@Suite("Speaker echo")
struct SpeakerEchoTests {
    @Test("the echo is found at its lag and level, and a mic that doesn't follow the Mac side has none")
    func estimate() throws {
        let remote = voice(seconds: 30, hz: 220, amplitude: 0.2, seed: 1)
        let mine = voice(seconds: 30, hz: 330, amplitude: 0.2, seed: 2)
        let noise = roomNoise(count: remote.count, seed: 3)

        let speakers = try withTake(mac: remote, mic: adding(echo(of: remote, delay: 0.12, decibels: -3), noise)) { try SideLevels(reading: $0) }
        let headphones = try withTake(mac: remote, mic: adding(mine, noise)) { try SideLevels(reading: $0) }

        let heard = SpeakerEcho(mac: try #require(speakers).mac[...], mic: try #require(speakers).mic[...])
        #expect((2...3).contains(heard.lag))
        #expect(abs(10 * log10(heard.gain) + 3) < 2, "gain \(10 * log10(heard.gain)) dB")
        #expect(SpeakerEcho(mac: try #require(headphones).mac[...], mic: try #require(headphones).mic[...]) == .none)
    }

    @Test("the Mac side's echo is not you, even when it comes back louder than the Mac side")
    func echoIsNotYou() throws {
        let remote = voice(seconds: 20, hz: 220, amplitude: 0.1, seed: 4)
        let mic = adding(echo(of: remote, delay: 0.12, decibels: 8), roomNoise(count: remote.count, seed: 5))
        let spans = [(0.0, 5.0), (5.0, 10.0), (10.0, 15.0), (15.0, 20.0)]

        let labelled = try withTake(mac: remote, mic: mic) { stereo in
            let levels = try #require(try SideLevels(reading: stereo))
            #expect(SpeakerSideAttribution.micDominates(mic: levels.mic[100..<200], mac: levels.mac[100..<200]), "the plain rule calls the echo you")
            return try SpeakerSideAttribution.label(segments: segments(spans), stereo: stereo, meLabel: "Me")
        }

        #expect(labelled.map(\.speaker) == Array(repeating: "Speaker 1", count: spans.count))
    }

    @Test("you speaking after the other side, with its echo still on your mic, are you")
    func youAfterTheEcho() throws {
        let remote = voice(seconds: 10, hz: 220, amplitude: 0.1, seed: 6)
        let mine = voice(seconds: 10, hz: 330, amplitude: 0.1, seed: 7)
        let mac = remote + silence(seconds: 10)
        let mic = adding(echo(of: mac, delay: 0.12, decibels: 0), silence(seconds: 10) + mine, roomNoise(count: mac.count, seed: 8))

        let labelled = try withTake(mac: mac, mic: mic) { stereo in
            try SpeakerSideAttribution.label(segments: segments([(0, 10), (10, 20)]), stereo: stereo, meLabel: "Me")
        }

        #expect(labelled.map(\.speaker) == ["Speaker 1", "Me"])
    }

    @Test("your voice over the other side and its echo is still you")
    func doubleTalk() throws {
        let remote = voice(seconds: 40, hz: 220, amplitude: 0.1, seed: 9)
        let mine = silence(seconds: 30) + voice(seconds: 6, hz: 330, amplitude: 0.4, seed: 10) + silence(seconds: 4)
        let mic = adding(echo(of: remote, delay: 0.12, decibels: 0), mine, roomNoise(count: remote.count, seed: 11))

        let labelled = try withTake(mac: remote, mic: mic) { stereo in
            try SpeakerSideAttribution.label(
                segments: segments([(0, 10), (10, 20), (20, 30), (30, 36), (36, 40)]), stereo: stereo, meLabel: "Me"
            )
        }

        #expect(labelled.map(\.speaker) == ["Speaker 1", "Speaker 1", "Speaker 1", "Me", "Speaker 1"])
    }

    @Test("with headphones the sides are compared as recorded")
    func headphonesAsRecorded() throws {
        let remote = voice(seconds: 10, hz: 220, amplitude: 0.1, seed: 12) + silence(seconds: 5)
            + voice(seconds: 10, hz: 220, amplitude: 0.1, seed: 13)
        let mine = silence(seconds: 10) + voice(seconds: 10, hz: 330, amplitude: 0.1, seed: 14)
            + voice(seconds: 5, hz: 330, amplitude: 0.4, seed: 15)
        let mic = adding(mine, roomNoise(count: remote.count, seed: 16))
        let spans = [(0.0, 10.0), (10.0, 15.0), (15.0, 20.0), (20.0, 25.0)]

        let (labelled, asRecorded) = try withTake(mac: remote, mic: mic) { stereo in
            let levels = try #require(try SideLevels(reading: stereo))
            let asRecorded = spans.map { span in
                let windows = Int(span.0 / SideLevels.window)..<Int(span.1 / SideLevels.window)
                return SpeakerSideAttribution.micDominates(mic: levels.mic[windows], mac: levels.mac[windows]) ? "Me" : "Speaker 1"
            }
            return (try SpeakerSideAttribution.label(segments: segments(spans), stereo: stereo, meLabel: "Me"), asRecorded)
        }

        #expect(labelled.map(\.speaker) == ["Speaker 1", "Me", "Speaker 1", "Me"])
        #expect(labelled.map(\.speaker) == asRecorded)
    }

    @Test("a live line the echo spoke stays the other side's, and one you spoke is yours")
    func liveLines() {
        let remote = voice(seconds: 15, hz: 220, amplitude: 0.1, seed: 17)
        let mine = voice(seconds: 5, hz: 330, amplitude: 0.1, seed: 18)
        let mac = remote + silence(seconds: 5)
        let mic = adding(echo(of: mac, delay: 0.06, decibels: 8), silence(seconds: 15) + mine, roomNoise(count: mac.count, seed: 19))
        let feed = LiveTakeFeed()
        for start in stride(from: 0, to: mac.count, by: 1_600) {
            feed.mac(Array(mac[start..<min(start + 1_600, mac.count)]))
            feed.mic(Array(mic[start..<min(start + 1_600, mic.count)]))
        }
        let speakers = LiveMeetingSpeakers(feed: feed, meLabel: "Me", labeler: nil)

        let lines = segments([(5, 10), (10, 15), (15, 19.5)]).map { speakers.firstLabel(for: $0) }

        #expect(lines == ["Speaker 1", "Speaker 1", "Me"])
    }
}

