import Foundation
import Testing
@preconcurrency import WhisperKit
@testable import ParolaCore

private let rate = WhisperKit.sampleRate

/// Each sample holds its own time, and the pauses hold silence, so a fake engine can tell which stretch it was handed.
private func speech(seconds: Double, pauses: [Range<Double>]) -> [Float] {
    (0..<Int(seconds * Double(rate))).map { index in
        let time = Double(index) / Double(rate)
        return pauses.contains { $0.contains(time) } ? 0 : Float(time)
    }
}

/// cs-it-en-short from the bench, pinned to Italian: the line at 76.8 s held "Let's move on to the next point."
/// (78.2–79.9 s) before an Italian turn, came out in Italian only, and the whole line was heard as Italian.
private let italianLine = TranscriptionSegment(
    start: 76.8, end: 93.9, text: " Tra i fenomeni meteorologici di forte intensità regionali e stagionali ci sono le tormente."
)
private let shortTurn = speech(seconds: 96, pauses: [70..<78.16, 79.86..<80.76])

private actor TurnsEngine {
    var detections: [Double] = []
    var decodes: [(start: Double, end: Double, language: String?)] = []
    /// Where the stretch handed over ends, for each English turn.
    let english: [Range<Double>]

    init(english: [Range<Double>]) {
        self.english = english
    }

    func detect(_ window: [Float]) -> [String: Double] {
        let latest = Double(window.max() ?? 0)
        detections.append(latest)
        return english.contains { $0.contains(latest) } ? ["en": 0.9, "it": 0.08] : ["it": 0.95, "en": 0.03]
    }

    func decode(_ window: [Float], _ options: DecodingOptions) -> [TranscriptionSegment] {
        let length = Float(window.count) / Float(rate)
        let start = Double(window.first { $0 > 0 } ?? 0)
        decodes.append((start, Double(window.max() ?? 0), options.language))
        let text = options.language == "en" ? " Let's move on to the next point." : italianLine.text
        return [TranscriptionSegment(start: 0, end: length, text: text)]
    }
}

private actor AudioLog {
    private(set) var audio: [[Float]] = []

    func add(_ samples: [Float]) {
        audio.append(samples)
    }
}

@Suite("A line that runs over two turns")
struct TurnChangeTests {
    private let options = WhisperKitTranscriber.decodingOptions(for: TranscriptionOptions(), pin: (language: "it", detectLanguage: false))

    @Test("the short turn in another language and the rest of the line are each decoded again in their own language")
    func shortTurnComesBack() async throws {
        let engine = TurnsEngine(english: [0..<80.5])
        let window = WindowLanguages.Heard(text: italianLine.text, probabilities: ["it": 0.84, "en": 0.14])
        let out = try await LanguageSwitches.redecoded(
            [italianLine], in: shortTurn, pinned: "it", windows: [window], speaks: ["en", "it"], options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == [" Let's move on to the next point.", italianLine.text])
        let decodes = await engine.decodes
        #expect(decodes.map(\.language) == ["en", "it"])
        #expect(abs(decodes[0].start - 78.16) < 0.01 && abs(decodes[1].end - 94.9) < 0.01)
        #expect(out[0].end <= out[1].start && abs(Double(out[0].end) - 80.3) < 0.06)
    }

    @Test("once a line was heard in another language, a short turn dropped from a line its window was sure of comes back")
    func droppedShortTurnComesBack() async throws {
        // cs-it-en-short: "Sorry, can you say that again?" (22.8–24.7 s) was left out of a window heard it 0.99; the window
        // heard en 0.52 later held "Ok, that sounds good to me."
        let lines = [
            TranscriptionSegment(start: 21.6, end: 38.8, text: " Se attraversate il mar baltico settentrionale in inverno."),
            TranscriptionSegment(start: 53.5, end: 56.1, text: " Ok, that sounds good to me."),
        ]
        let windows = [
            WindowLanguages.Heard(text: lines[0].text, probabilities: ["it": 0.99, "en": 0.01]),
            WindowLanguages.Heard(text: " Tuttavia, lo spazio Schengen funziona come un unico paese." + lines[1].text, probabilities: ["en": 0.52, "it": 0.46]),
        ]
        let audio = speech(seconds: 60, pauses: [20..<22.82, 24.66..<25.56, 52..<53.6])
        let engine = TurnsEngine(english: [0..<25, 53..<57])
        let out = try await LanguageSwitches.redecoded(
            lines, in: audio, pinned: "it", windows: windows, speaks: ["en", "it"], options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == [" Let's move on to the next point.", italianLine.text, " Let's move on to the next point."])
        #expect(await engine.detections.count == 2)
        #expect(await engine.decodes.map(\.language) == ["en", "it", "en"])
        let italianOnly = TurnsEngine(english: [0..<25])
        let kept = try await LanguageSwitches.redecoded(
            lines, in: audio, pinned: "it", windows: windows, speaks: ["en", "it"], options: options,
            detect: { await italianOnly.detect($0) }, decode: { await italianOnly.decode($0, $1) }
        )
        #expect(kept.map(\.text) == lines.map(\.text))
        #expect(await italianOnly.detections.count == 1)
    }

    @Test("a line that pauses in one language is heard either side and prints as decoded")
    func oneLanguageStays() async throws {
        let engine = TurnsEngine(english: [])
        let out = try await LanguageSwitches.heard(
            [italianLine], in: shortTurn, decodedAs: "it", among: ["it", "en"], options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == [italianLine.text])
        #expect(await engine.detections.count == 2)
        #expect(await engine.decodes.isEmpty)
    }

    /// cs-it-en's live take: a Stop paid two detects and then two decodes over a line's two turns. The decodes can reuse
    /// the detects' encoder passes only when they are handed the very same audio.
    @Test("live, each turn of a line is decoded again over exactly the audio it was heard over")
    func liveTurnsDecodeTheAudioTheyWereHeardOver() async throws {
        let heard = AudioLog(), decoded = AudioLog()
        let engine = TurnsEngine(english: [0..<80.5])
        let out = try await LanguageSwitches.heard(
            [italianLine], in: shortTurn, decodedAs: "it", among: ["it", "en"], bounds: (75, nil), options: options,
            detect: { await heard.add($0); return await engine.detect($0) },
            decode: { await decoded.add($0); return await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == [" Let's move on to the next point.", italianLine.text])
        let decodedAudio = await decoded.audio, heardAudio = await heard.audio
        #expect(decodedAudio.count == 2)
        #expect(decodedAudio == heardAudio)
    }

    @Test("a turn changes only at a clear pause with a second of speech either side")
    func turnChangeNeedsAClearPause() {
        let clear = speech(seconds: 28, pauses: [0..<20.5, 23..<23.6])
        #expect(TurnChange.at(in: clear, from: 20.5, to: 28).map { abs($0 - 23.3) < 0.06 } == true)
        let early = speech(seconds: 28, pauses: [0..<20, 20.7..<21.3])
        #expect(TurnChange.at(in: early, from: 20, to: 28) == nil)
        let noisy = clear.enumerated().map { index, sample in
            (23..<23.6).contains(Double(index) / Double(rate)) ? Float(index) / Float(rate) / 5 : sample
        }
        #expect(TurnChange.at(in: noisy, from: 20.5, to: 28) == nil)
    }
}
