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
    spans.enumerated().map { index, span in
        TranscriptSegment(id: index, start: span.0, end: span.1, text: "line \(index)", speaker: "Speaker 1")
    }
}

@Suite("Speaker echo")
struct SpeakerEchoTests {
    @Test("the echo is found at its lag and level, and a mic that doesn't follow the Mac side has none")
    func estimate() throws {
        let remote = voice(seconds: 30, hz: 220, amplitude: 0.2, seed: 1)
        let mine = voice(seconds: 30, hz: 330, amplitude: 0.2, seed: 2)
        let noise = roomNoise(count: remote.count, seed: 3)

        let echoed = adding(echo(of: remote, delay: 0.12, decibels: -3), noise)
        let speakers = try withTake(mac: remote, mic: echoed) { try SideLevels(reading: $0) }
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
            let plainRule = SpeakerSideAttribution.micDominates(mic: levels.mic[100..<200], mac: levels.mac[100..<200])
            #expect(plainRule, "the plain rule calls the echo you")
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

    @Test("an echo coming back louder than it usually does is still not you, on a file or live")
    func loudEchoLineIsNotYou() throws {
        let remote = voice(seconds: 40, hz: 220, amplitude: 0.1, seed: 44)
        let usual = echo(of: remote, delay: 0.06, decibels: 6)
        let louder = echo(of: remote, delay: 0.06, decibels: 13)
        let mic = adding(Array(usual[..<(20 * 16_000)] + louder[(20 * 16_000)..<(25 * 16_000)] + usual[(25 * 16_000)...]),
                         roomNoise(count: remote.count, seed: 45))
        let spans = [(0.0, 10.0), (10.0, 20.0), (20.0, 25.0), (25.0, 35.0)]

        let labelled = try withTake(mac: remote, mic: mic) { stereo in
            let levels = try #require(try SideLevels(reading: stereo))
            let louder = SpeakerSideAttribution.micDominates(mic: levels.mic[400..<500], mac: levels.mac[400..<500])
            #expect(louder, "13 dB over the call, the louder echo beats it by the plain rule's margin and more")
            return try SpeakerSideAttribution.label(segments: segments(spans), stereo: stereo, meLabel: "Me")
        }
        let feed = LiveTakeFeed()
        for start in stride(from: 0, to: remote.count, by: 1_600) {
            feed.mac(Array(remote[start..<min(start + 1_600, remote.count)]))
            feed.mic(Array(mic[start..<min(start + 1_600, mic.count)]))
        }
        let live = LiveMeetingSpeakers(feed: feed, meLabel: "Me", labeler: nil)

        #expect(labelled.map(\.speaker) == Array(repeating: "Speaker 1", count: spans.count))
        #expect(segments(spans).map { live.firstLabel(for: $0) } == Array(repeating: "Speaker 1", count: spans.count))
    }

    @Test("you breaking in 11 dB over the echo are you; 7 dB over it, as an echo line runs, you can't be told from it")
    func quietDoubleTalk() throws {
        let remote = voice(seconds: 40, hz: 220, amplitude: 0.1, seed: 49)
        let echoed = echo(of: remote, delay: 0.06, decibels: 6)
        let spans = segments([(0, 10), (10, 20), (20, 30), (30, 36), (36, 40)])
        func labels(mine decibels: Float) throws -> [String?] {
            let mine = silence(seconds: 30) + voice(seconds: 6, hz: 330, amplitude: 0.2 * pow(10, decibels / 20), seed: 50) + silence(seconds: 4)
            let mic = adding(echoed, mine, roomNoise(count: remote.count, seed: 51))
            return try withTake(mac: remote, mic: mic) { try SpeakerSideAttribution.label(segments: spans, stereo: $0, meLabel: "Me") }.map(\.speaker)
        }

        #expect(try labels(mine: 11) == ["Speaker 1", "Speaker 1", "Speaker 1", "Me", "Speaker 1"])
        #expect(try labels(mine: 7) == Array(repeating: "Speaker 1", count: 5))
    }

    @Test("you answering as the other side stops, its echo's tail at the start of your line, are you")
    func answerOverTheEchoTail() throws {
        let remote = voice(seconds: 20, hz: 220, amplitude: 0.1, seed: 46)
        let mine = voice(seconds: 4, hz: 330, amplitude: 0.1, seed: 47)
        let mac = remote + silence(seconds: 6)
        let mic = adding(echo(of: mac, delay: 0.12, decibels: 6), silence(seconds: 20) + mine, roomNoise(count: mac.count, seed: 48))

        let labelled = try withTake(mac: mac, mic: mic) { stereo in
            try SpeakerSideAttribution.label(segments: segments([(10, 19.8), (19.8, 23.5)]), stereo: stereo, meLabel: "Me")
        }

        #expect(labelled.map(\.speaker) == ["Speaker 1", "Me"])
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

@Suite("Mic gate in a meeting's mono mix")
struct MicGateTests {
    private struct Fold {
        let mac: [Float]
        let mic: [Float]
        let mono: [Float]
        let downmixed: [Float]
        /// What WhisperKit gets in the take's place: nil when the mic never echoes the call.
        let echoless: [Float]?
        let gate: MicGate?
    }

    private func fold(mac: [Float], mic: [Float]) throws -> Fold {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-test-gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let macFile = try TestAudio.write(channels: [mac], sampleRate: rate, to: dir.appendingPathComponent("mac.wav"))
        let micFile = try TestAudio.write(channels: [mic], sampleRate: rate, to: dir.appendingPathComponent("mic.wav"))
        let stereo = dir.appendingPathComponent("stereo.wav")
        let mono = dir.appendingPathComponent("mono.wav")
        let again = dir.appendingPathComponent("again.wav")
        let echoless = dir.appendingPathComponent("echoless.wav")
        let start = Date()
        try MeetingTakeMixer.mix(mac: macFile, mic: micFile, macStart: start, micStart: start, into: stereo, mono: mono)
        try MeetingTakeMixer.downmix(stereo: stereo, into: again)
        let madeEcholess = try MeetingTakeMixer.echolessDownmix(stereo: stereo, into: echoless)
        #expect(madeEcholess == FileManager.default.fileExists(atPath: echoless.path))
        let levels = try #require(try SideLevels(reading: stereo))
        return Fold(
            mac: mac, mic: mic, mono: try TestAudio.read(mono).channels[0], downmixed: try TestAudio.read(again).channels[0],
            echoless: madeEcholess ? try TestAudio.read(echoless).channels[0] : nil, gate: MicGate(levels: levels)
        )
    }

    /// How far the mono mix strays from half the Mac side plus `micShare` of half the mic, between two times.
    private func stray(_ fold: Fold, micShare: Float, from start: Double, to end: Double, in mono: [Float]? = nil) -> Float {
        let mixed = mono ?? fold.mono
        return (Int(start * rate)..<Int(end * rate)).map { abs(mixed[$0] - (fold.mac[$0] + micShare * fold.mic[$0]) / 2) }.max() ?? 1
    }

    @Test("where the mic only echoes the call the mix turns it well down, and where you speak your voice is in it")
    func echoOutYouIn() throws {
        let remote = voice(seconds: 10, hz: 220, amplitude: 0.1, seed: 20)
        let mine = voice(seconds: 5, hz: 330, amplitude: 0.1, seed: 21)
        let mac = remote + silence(seconds: 5)
        let mic = adding(echo(of: mac, delay: 0.12, decibels: 0), silence(seconds: 10) + mine, roomNoise(count: mac.count, seed: 22))

        let folded = try fold(mac: mac, mic: mic)

        #expect(stray(folded, micShare: MicGate.ducked, from: 0.5, to: 9.5) < 0.0001, "the call, its echo 15 dB down")
        #expect(stray(folded, micShare: 1, from: 10.2, to: 14.5) < 0.0001, "the call and your mic, as recorded")
        #expect(stray(folded, micShare: MicGate.ducked, from: 0.5, to: 9.5, in: folded.downmixed) < 0.0001, "a downmix gates the same")
        #expect(stray(folded, micShare: 1, from: 10.2, to: 14.5, in: folded.downmixed) < 0.0001)
        #expect(folded.echoless == folded.downmixed, "WhisperKit gets the same mix")
    }

    @Test("your voice over the call stays in the mix, and the call's echo around it is turned down")
    func doubleTalkStaysIn() throws {
        let remote = voice(seconds: 20, hz: 220, amplitude: 0.1, seed: 23)
        let mine = silence(seconds: 12) + voice(seconds: 4, hz: 330, amplitude: 0.4, seed: 24) + silence(seconds: 4)
        let mic = adding(echo(of: remote, delay: 0.12, decibels: 0), mine, roomNoise(count: remote.count, seed: 25))

        let folded = try fold(mac: remote, mic: mic)

        #expect(stray(folded, micShare: MicGate.ducked, from: 1, to: 11) < 0.0001)
        #expect(stray(folded, micShare: 1, from: 12.2, to: 15.6) < 0.0001)
        #expect(stray(folded, micShare: MicGate.ducked, from: 17, to: 19.5) < 0.0001)
    }

    @Test("your voice at the call's own level, which levels can't tell from the echo, is turned down with it, never cut")
    func doubleTalkAtTheCallsLevel() throws {
        let remote = voice(seconds: 20, hz: 220, amplitude: 0.1, seed: 33)
        let mine = silence(seconds: 12) + voice(seconds: 4, hz: 330, amplitude: 0.1, seed: 34) + silence(seconds: 4)
        let mic = adding(echo(of: remote, delay: 0.12, decibels: 0), mine, roomNoise(count: remote.count, seed: 35))

        let gate = try #require(try fold(mac: remote, mic: mic).gate)
        let gains = gate.gains(from: Int(12.2 * rate), count: Int(3.6 * rate), sampleRate: rate)

        #expect(gains.min() ?? 0 >= MicGate.ducked - 0.0001)
    }

    @Test("with the echo 10 dB over the call, your voice over it is still you and mostly up in the mix, and the echo around it is down")
    func loudEcho() throws {
        let remote = voice(seconds: 40, hz: 220, amplitude: 0.07, seed: 36)
        let mine = silence(seconds: 30) + voice(seconds: 6, hz: 330, amplitude: 0.75, seed: 37) + silence(seconds: 4)
        let mic = adding(echo(of: remote, delay: 0.12, decibels: 10), mine, roomNoise(count: remote.count, seed: 38))

        let folded = try fold(mac: remote, mic: mic)
        let labelled = try withTake(mac: remote, mic: mic) { stereo in
            try SpeakerSideAttribution.label(
                segments: segments([(0, 10), (10, 20), (20, 30), (30, 36), (36, 40)]), stereo: stereo, meLabel: "Me"
            )
        }

        #expect(labelled.map(\.speaker) == ["Speaker 1", "Speaker 1", "Speaker 1", "Me", "Speaker 1"])
        #expect(stray(folded, micShare: MicGate.ducked, from: 1, to: 29) < 0.0001)
        let yours = try #require(folded.gate).gains(from: Int(30.2 * rate), count: Int(5.4 * rate), sampleRate: rate)
        #expect(yours.min() ?? 0 >= MicGate.ducked - 0.0001)
        #expect(yours.reduce(0, +) / Float(yours.count) > 0.5)
    }

    @Test("when the speakers get louder mid-take, the echo after is still told from you and turned down")
    func echoGainChanges() throws {
        let quieter = voice(seconds: 30, hz: 220, amplitude: 0.1, seed: 39)
        let louder = voice(seconds: 36, hz: 220, amplitude: 0.1, seed: 40)
        let mac = quieter + silence(seconds: 4) + silence(seconds: 6) + louder + silence(seconds: 4)
        let echoed = echo(of: quieter + silence(seconds: 10), delay: 0.12, decibels: 0)
            + echo(of: louder + silence(seconds: 4), delay: 0.12, decibels: 10)
        let mine = silence(seconds: 30) + voice(seconds: 4, hz: 330, amplitude: 0.1, seed: 41) + silence(seconds: 42)
            + voice(seconds: 4, hz: 330, amplitude: 0.1, seed: 42)
        let mic = adding(echoed, mine, roomNoise(count: mac.count, seed: 43))

        let folded = try fold(mac: mac, mic: mic)
        let labelled = try withTake(mac: mac, mic: mic) { stereo in
            try SpeakerSideAttribution.label(
                segments: segments([(5, 15), (15, 25), (30, 34), (50, 60), (60, 70), (76, 80)]), stereo: stereo, meLabel: "Me"
            )
        }

        #expect(labelled.map(\.speaker) == ["Speaker 1", "Speaker 1", "Me", "Speaker 1", "Speaker 1", "Me"])
        #expect(stray(folded, micShare: MicGate.ducked, from: 5, to: 25) < 0.0001)
        #expect(stray(folded, micShare: MicGate.ducked, from: 50, to: 70) < 0.0001)
    }

    @Test("the mic comes up and goes down over ten milliseconds, never in a step")
    func fadesNeverStep() throws {
        let remote = voice(seconds: 10, hz: 220, amplitude: 0.1, seed: 26)
        let mine = voice(seconds: 5, hz: 330, amplitude: 0.1, seed: 27)
        let mac = remote + silence(seconds: 5)
        let mic = adding(echo(of: mac, delay: 0.12, decibels: 0), silence(seconds: 10) + mine, roomNoise(count: mac.count, seed: 28))

        let gate = try #require(try fold(mac: mac, mic: mic).gate)
        let gains = gate.gains(from: 0, count: mac.count, sampleRate: rate)

        #expect(gains.contains(MicGate.ducked) && gains.contains(1))
        let steepest = zip(gains, gains.dropFirst()).map { abs($1 - $0) }.max() ?? 1
        #expect(steepest <= (1 - MicGate.ducked) / 160 + 0.0001)
    }

    @Test("with headphones the mix is the two sides averaged, as recorded, and WhisperKit reads the take itself")
    func headphonesAsRecorded() throws {
        let remote = voice(seconds: 10, hz: 220, amplitude: 0.1, seed: 29) + silence(seconds: 5)
            + voice(seconds: 5, hz: 220, amplitude: 0.1, seed: 30)
        let mine = silence(seconds: 10) + voice(seconds: 10, hz: 330, amplitude: 0.1, seed: 31)
        let mic = adding(mine, roomNoise(count: remote.count, seed: 32))

        let folded = try fold(mac: remote, mic: mic)

        #expect(folded.gate == nil)
        #expect(stray(folded, micShare: 1, from: 0, to: 19.9) < 0.000001)
        #expect(folded.echoless == nil, "WhisperKit reads the take as it is")
    }
}
