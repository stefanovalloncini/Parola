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

/// cs-it-en-short from the T53 bench, pinned to Italian: the line at 76.8 s held "Let's move on to the next point."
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
    /// The mean log-probability each language's decode comes out with.
    let likelihood: [String: Float]

    init(english: [Range<Double>], likelihood: [String: Float] = [:]) {
        self.english = english
        self.likelihood = likelihood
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
        return [TranscriptionSegment(start: 0, end: length, text: text, avgLogprob: likelihood[options.language ?? ""] ?? 0)]
    }
}

/// Hears a stretch as English in the share of its speech that is English, the way a short remark inside a longer turn
/// leaves Whisper less sure of the longer turn's language.
private actor MixEngine {
    var detections = 0
    var decodes: [(first: Double, last: Double, language: String?)] = []
    let english: [Range<Double>]

    init(english: [Range<Double>]) {
        self.english = english
    }

    func detect(_ window: [Float]) -> [String: Double] {
        detections += 1
        let spoken = window.filter { $0 > 0 }
        let share = Double(spoken.count { time in english.contains { $0.contains(Double(time)) } }) / Double(max(1, spoken.count))
        return ["en": share, "it": 1 - share]
    }

    func decode(_ window: [Float], _ options: DecodingOptions) -> [TranscriptionSegment] {
        let spoken = window.filter { $0 > 0 }
        decodes.append((Double(spoken.min() ?? 0), Double(spoken.max() ?? 0), options.language))
        let text = options.language == "en" ? " Sorry, can you say that again?" : " Si tratta di spiagge adatte alle famiglie."
        return [TranscriptionSegment(start: 0, end: Float(window.count) / Float(rate), text: text)]
    }
}

/// A 26 s Italian line whose longest pause (74–75.2 s) falls inside the Italian, with an English remark at 81.7–84 s
/// between two shorter pauses.
private let remarkLine = TranscriptionSegment(start: 70, end: 96, text: " Si tratta di spiagge adatte alle famiglie.")
private let remarkAudio = speech(seconds: 100, pauses: [0..<70, 74..<75.2, 80.8..<81.7, 84..<84.9, 96..<100])

/// A lesson at 2:40:14, pinned to English: the lecturer's "if you go to Settimo Milanese" after a pause, heard as Italian.
private let accentLine = TranscriptionSegment(start: 66.9, end: 84.4, text: " For example, if you go to 7 Milanese,")
private let accentAudio = speech(seconds: 90, pauses: [0..<66.9, 70..<74.1, 76.5..<90])

private actor AccentEngine {
    var decodes: [String?] = []
    let italian: String
    let english: String

    init(italian: String = " Il figurato settimo milanese", english: String = " For example,") {
        self.italian = italian
        self.english = english
    }

    func detect(_ window: [Float]) -> [String: Double] {
        Double(window.max() ?? 0) > 74.1 ? ["it": 0.994, "en": 0.005] : ["en": 0.854, "it": 0.14]
    }

    func decode(_ window: [Float], _ options: DecodingOptions) -> [TranscriptionSegment] {
        decodes.append(options.language)
        let text = options.language == "it" ? italian : english
        return [TranscriptionSegment(start: 0, end: Float(window.count) / Float(rate), text: text)]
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
        #expect(decodes.map(\.language) == ["en", "it", "it"], "the turn is weighed against its own audio decoded in Italian")
        try #require(decodes.count == 3)
        #expect(abs(decodes[0].start - 78.16) < 0.01 && abs(decodes[1].end - 94.9) < 0.01)
        #expect(abs(decodes[2].start - 78.16) < 0.01 && abs(decodes[2].end - decodes[0].end) < 0.01)
        #expect(out[0].end <= out[1].start && abs(Double(out[0].end) - 80.3) < 0.06)
    }

    @Test("a turn heard in another language whose decode writes a word of the line again leaves the line as it was")
    func accentedNameStaysInItsLine() async throws {
        let engine = AccentEngine()
        let window = WindowLanguages.Heard(text: accentLine.text, probabilities: ["en": 0.85, "it": 0.14])
        let out = try await LanguageSwitches.redecoded(
            [accentLine], in: accentAudio, pinned: "en", windows: [window], speaks: ["en", "it"],
            options: WhisperKitTranscriber.decodingOptions(for: TranscriptionOptions(), pin: (language: "en", detectLanguage: false)),
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )

        #expect(out.map(\.text) == [accentLine.text])
        #expect(await engine.decodes == ["en", "it"], "the line was heard as two turns")
        let turn = [TranscriptionSegment(start: 0, end: 2, text: " Sorry, can you say that again?")]
        #expect(!LanguageSwitches.writesAgain(turn, of: [italianLine]))
    }

    /// A clearly spoken Italian sentence inside an Italian line, heard as English at 0.84 over its five seconds: decoded in
    /// English it came out translated, a little less likely than the same audio decoded in Italian.
    @Test("a turn whose decode in the other language reads less likely than its audio in the line's own leaves the line")
    func translatedTurnLeavesTheLine() async throws {
        func checked(english: Float, italian: Float) async throws -> (out: [String], decodes: [String?]) {
            let engine = TurnsEngine(english: [0..<80.5], likelihood: ["en": english, "it": italian])
            let window = WindowLanguages.Heard(text: italianLine.text, probabilities: ["it": 0.84, "en": 0.14])
            let out = try await LanguageSwitches.redecoded(
                [italianLine], in: shortTurn, pinned: "it", windows: [window], speaks: ["en", "it"], options: options,
                detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
            )
            return (out.map(\.text), await engine.decodes.map(\.language))
        }
        let translated = try await checked(english: -0.27, italian: -0.21)
        #expect(translated.out == [italianLine.text])
        #expect(translated.decodes == ["en", "it", "it"])
        let spoken = try await checked(english: -0.08, italian: -0.44)
        #expect(spoken.out == [" Let's move on to the next point.", italianLine.text])
    }

    @Test("a turn in another language that shares one loanword with what the line wrote for it is still decoded in its language")
    func loanwordDoesNotHoldATurn() async throws {
        let line = TranscriptionSegment(start: 66.9, end: 84.4, text: " Okay, so, let's have the meeting tomorrow at ten.")
        let engine = AccentEngine(italian: " Facciamo il meeting domani alle dieci.", english: " Okay, so,")
        let window = WindowLanguages.Heard(text: line.text, probabilities: ["en": 0.85, "it": 0.14])
        let out = try await LanguageSwitches.redecoded(
            [line], in: accentAudio, pinned: "en", windows: [window], speaks: ["en", "it"],
            options: WhisperKitTranscriber.decodingOptions(for: TranscriptionOptions(), pin: (language: "en", detectLanguage: false)),
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )

        #expect(out.map(\.text) == [" Okay, so,", " Facciamo il meeting domani alle dieci."])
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
        #expect(await engine.decodes.map(\.language) == ["en", "it", "it", "en", "it"])
        let italianOnly = TurnsEngine(english: [0..<25])
        let kept = try await LanguageSwitches.redecoded(
            lines, in: audio, pinned: "it", windows: windows, speaks: ["en", "it"], options: options,
            detect: { await italianOnly.detect($0) }, decode: { await italianOnly.decode($0, $1) }
        )
        #expect(kept.map(\.text) == lines.map(\.text))
        #expect(await italianOnly.detections.count == 1)
    }

    /// The lecture of 2026-11-13: a turn heard near the end of a 75-minute take had every other line of it heard again,
    /// 244 encoder passes, and the two it changed were an accent heard as Italian.
    @Test("a short turn is looked for only within a reach of speech from a turn heard in another language")
    func shortTurnsAreHeardOnlyNearATurn() async throws {
        let remark = TranscriptionSegment(start: 53.5, end: 56.1, text: " Ok, that sounds good to me.")
        let between = [
            TranscriptionSegment(start: 57, end: 75, text: " Si tratta di spiagge adatte alle famiglie."),
            TranscriptionSegment(start: 76, end: 94, text: " Tuttavia, lo spazio Schengen funziona come un unico paese."),
        ]
        let far = TranscriptionSegment(start: 120, end: 135, text: " Internet riunisce in sé alcuni elementi.")
        let audio = speech(seconds: 140, pauses: [52..<53.6, 119..<120, 123.5..<124.3])
        func checked(_ lines: [TranscriptionSegment]) async throws -> (out: [String], detections: Int) {
            let windows = lines.map { line in
                let heard = line.text == remark.text ? ["en": 0.52, "it": 0.46] : ["it": 0.99, "en": 0.01]
                return WindowLanguages.Heard(text: line.text, probabilities: heard)
            }
            let engine = TurnsEngine(english: [53..<57, 119..<124])
            let out = try await LanguageSwitches.redecoded(
                lines, in: audio, pinned: "it", windows: windows, speaks: ["en", "it"], options: options,
                detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
            )
            return (out.map(\.text), await engine.detections.count)
        }
        let apart = try await checked([remark] + between + [far])
        #expect(apart.detections == 1)
        #expect(apart.out == [" Let's move on to the next point."] + (between + [far]).map(\.text))
        let pausedBetween = try await checked([remark, far])
        #expect(pausedBetween.detections == 2, "a pause between two lines is no speech, however long")
        #expect(pausedBetween.out == [" Let's move on to the next point.", " Let's move on to the next point.", italianLine.text])
    }

    @Test("a line more than the reach of speech before a turn heard in another language isn't heard either")
    func shortTurnsBeforeATurnAreHeardOnlyWithinReach() async throws {
        let far = TranscriptionSegment(start: 10, end: 25, text: " Internet riunisce in sé alcuni elementi.")
        let between = [
            TranscriptionSegment(start: 27, end: 45, text: " Si tratta di spiagge adatte alle famiglie."),
            TranscriptionSegment(start: 46, end: 64, text: " Tuttavia, lo spazio Schengen funziona come un unico paese."),
        ]
        let remark = TranscriptionSegment(start: 65.5, end: 68.1, text: " Ok, that sounds good to me.")
        let lines = [far] + between + [remark]
        let windows = lines.map { line in
            let heard = line.text == remark.text ? ["en": 0.52, "it": 0.46] : ["it": 0.99, "en": 0.01]
            return WindowLanguages.Heard(text: line.text, probabilities: heard)
        }
        let engine = TurnsEngine(english: [9..<14, 65..<69])
        let out = try await LanguageSwitches.redecoded(
            lines, in: speech(seconds: 80, pauses: [13.5..<14.3, 64..<65.6]), pinned: "it", windows: windows,
            speaks: ["en", "it"], options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(await engine.detections.count == 1)
        #expect(out.map(\.text) == ([far] + between).map(\.text) + [" Let's move on to the next point."])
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

    /// dict-mix-en-it-en at the Stop: a decode at 23.4 s had heard the first line whole, and the Stop heard it again.
    @Test("a line a decode's window already heard whole isn't heard again; a line that grew past its window is")
    func windowsHeardWholeAreNotHeardAgain() async throws {
        let audio = speech(seconds: 10, pauses: [0..<0.5, 3..<4, 7..<10])
        let lines = [
            TranscriptionSegment(start: 20.5, end: 23, text: " Let me check the numbers first."),
            TranscriptionSegment(start: 24, end: 27, text: italianLine.text),
        ]
        let context = StreamingRealtimeLoop.ConfirmContext(window: audio, windowStart: 20, language: "it", before: nil, after: nil)
        func heard(_ windows: [WindowLanguages.Heard]) async throws -> (out: [String], detections: Int) {
            let engine = TurnsEngine(english: [0..<3.5])
            let out = try await StreamingTranscriptionSession.heard(
                lines, in: context, among: ["it", "en"], windows: windows, options: options,
                detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
            )
            return (out.map(\.text), await engine.detections.count)
        }
        let english = ["en": 0.9, "it": 0.05]
        let whole = try await heard([WindowLanguages.Heard(text: "", probabilities: english, inTake: 20...23.4)])
        #expect(whole.detections == 1)
        #expect(whole.out == [" Let's move on to the next point.", italianLine.text])
        let cut = WindowLanguages.Heard(text: "", probabilities: english, inTake: 20...22.2)
        let intoNext = WindowLanguages.Heard(text: "", probabilities: english, inTake: 20...24.6)
        #expect(try await heard([cut, intoNext]).detections == 2)
    }

    /// The turn is decoded again over the window's own audio, whose encoder pass the live decode already made.
    @Test("a window that ended in a line's pause stands for the turn before it, and its audio is what is decoded again")
    func windowEndingInThePauseHearsTheFirstTurn() async throws {
        let engine = TurnsEngine(english: [0..<80.5])
        let decoded = AudioLog()
        let firstTurn = LanguageSwitches.HeardWindow(start: 75.5, end: 80.5, probabilities: ["en": 0.9, "it": 0.08])
        let out = try await LanguageSwitches.heard(
            [italianLine], in: shortTurn, decodedAs: "it", among: ["it", "en"], bounds: (75, nil), windows: [firstTurn],
            options: options, detect: { await engine.detect($0) },
            decode: { await decoded.add($0); return await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == [" Let's move on to the next point.", italianLine.text])
        #expect(await engine.detections.count == 1)
        #expect(await decoded.audio.first == Array(shortTurn[Int(75.5 * Double(rate))..<Int(80.5 * Double(rate))]))
        #expect(out[0].start >= 75.5 && out[0].end <= out[1].start)
    }

    @Test("a side heard in doubt is cut at its own pauses, and the remark between them is decoded in its language")
    func doubtfulSideIsCutAtItsPauses() async throws {
        let engine = MixEngine(english: [81.7..<84])
        let out = try await LanguageSwitches.heard(
            [remarkLine], in: remarkAudio, decodedAs: "it", among: ["it", "en"], options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == [remarkLine.text, " Sorry, can you say that again?", remarkLine.text])
        #expect(await engine.detections == 2 + TurnChange.extraHearings)
        let decodes = await engine.decodes
        #expect(decodes.map(\.language) == ["it", "en", "it"])
        #expect(abs(decodes[1].first - 81.7) < 0.01 && abs(decodes[1].last - 84) < 0.01)
    }

    /// cs-it-en-short live: a line from 20.6 s held the end of an Italian turn, the pause before "Sorry, can you say that
    /// again?", the remark, and 7 s of the next Italian turn; the longest pause put the remark on the Italian side.
    @Test("a short remark just past a line's turn change comes back, though both sides were heard surely")
    func remarkBesideTheTurnChangeComesBack() async throws {
        let audio = speech(seconds: 100, pauses: [0..<70, 76..<77, 78.5..<79.3, 96..<100])
        let line = TranscriptionSegment(start: 70, end: 96, text: remarkLine.text)
        let engine = MixEngine(english: [77..<78.5])
        let out = try await LanguageSwitches.heard(
            [line], in: audio, decodedAs: "it", among: ["it", "en"], options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == [remarkLine.text, " Sorry, can you say that again?", remarkLine.text])
        #expect(await engine.detections == 3)
        let decodes = await engine.decodes
        #expect(decodes.map(\.language) == ["it", "en", "it"])
        #expect(abs(decodes[1].first - 77) < 0.01 && abs(decodes[1].last - 78.5) < 0.01)

        let italian = MixEngine(english: [])
        let same = try await LanguageSwitches.heard(
            [line], in: audio, decodedAs: "it", among: ["it", "en"], options: options,
            detect: { await italian.detect($0) }, decode: { await italian.decode($0, $1) }
        )
        #expect(same.map(\.text) == [line.text])
        #expect(await italian.detections == 3)
        #expect(await italian.decodes.isEmpty)
    }

    /// cs-it-en-short on the rig: a line over 21.5–51.5 s held "Sorry, can you say that again?", then 15 s of Italian, the
    /// line's longest pause and more Italian; the side holding the remark was heard as Italian at 0.98.
    @Test("a remark at the far end of a side heard surely comes back, from either side of that side's own longest pause")
    func remarkAtTheFarEndOfASideComesBack() async throws {
        let audio = speech(seconds: 100, pauses: [0..<40, 42..<43, 70..<72.5, 96..<100])
        let line = TranscriptionSegment(start: 40, end: 96, text: remarkLine.text)
        let engine = MixEngine(english: [40..<42])
        let out = try await LanguageSwitches.heard(
            [line], in: audio, decodedAs: "it", among: ["it", "en"], options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == [" Sorry, can you say that again?", remarkLine.text])
        #expect(await engine.detections == 3)
        let decodes = await engine.decodes
        #expect(decodes.map(\.language) == ["en", "it"])
        #expect(abs(decodes[0].first - 40) < 0.01 && abs(decodes[0].last - 42) < 0.01)
    }

    @Test("a line heard surely either side of its longest pause, or one with no pause, is never cut further")
    func sureOrUnpausedLinesAreNotCut() async throws {
        let italian = MixEngine(english: [])
        let sure = try await LanguageSwitches.heard(
            [remarkLine], in: remarkAudio, decodedAs: "it", among: ["it", "en"], options: options,
            detect: { await italian.detect($0) }, decode: { await italian.decode($0, $1) }
        )
        #expect(sure.map(\.text) == [remarkLine.text])
        #expect(await italian.detections == 3, "both sides, then the long side's part up to its own 81.25 s pause")
        #expect(await italian.decodes.isEmpty)
        let unpaused = MixEngine(english: [86..<88])
        let line = TranscriptionSegment(start: 85, end: 95, text: remarkLine.text)
        let whole = try await LanguageSwitches.heard(
            [line], in: remarkAudio, decodedAs: "it", among: ["it", "en"], options: options,
            detect: { await unpaused.detect($0) }, decode: { await unpaused.decode($0, $1) }
        )
        #expect(whole.map(\.text) == [remarkLine.text])
        #expect(await unpaused.detections == 1)
    }

    /// cs-it-en live: a decode written in English went from "It had been planned…" (44.1–48.5 s) to "It's an unpleasant
    /// thing…" (61.5 s), with the Italian turn between them never written.
    @Test("a turn a decode skipped between two lines is heard, even out of doubt, and decoded in its own language")
    func skippedTurnBetweenLinesComesBack() async throws {
        let audio = speech(seconds: 100, pauses: [0..<70, 80..<81, 88..<89, 96..<100])
        let lines = [
            TranscriptionSegment(start: 70, end: 80, text: " It had been planned to block the re-election."),
            TranscriptionSegment(start: 89, end: 96, text: " It's an unpleasant thing to have to say."),
        ]
        func heard(english: [Range<Double>]) async throws -> (out: [TranscriptionSegment], engine: MixEngine) {
            let engine = MixEngine(english: english)
            let out = try await LanguageSwitches.heard(
                lines, in: audio, decodedAs: "en", among: ["it", "en"], hearsLines: false, bounds: (69, nil), options: options,
                detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
            )
            return (out, engine)
        }
        let skipped = try await heard(english: [70..<80, 89..<96])
        #expect(skipped.out.map(\.text) == [lines[0].text, remarkLine.text, lines[1].text])
        #expect(await skipped.engine.detections == 1)
        #expect(await skipped.engine.decodes.map(\.language) == ["it"])
        #expect(skipped.out[1].start >= 80 && skipped.out[1].end <= 89)
    }

    /// cs-it-en live: a decode labelled Italian wrote the English line after an Italian turn and skipped that turn.
    @Test("a skipped stretch heard clearly in the decode's own language is decoded too, unless it repeats its lines or is unclear")
    func skippedTurnInTheDecodesOwnLanguageComesBack() async throws {
        let audio = speech(seconds: 100, pauses: [0..<70, 80..<81, 88..<89, 96..<100])
        let lines = [
            TranscriptionSegment(start: 70, end: 80, text: " It had been planned to block the re-election."),
            TranscriptionSegment(start: 89, end: 96, text: " It's an unpleasant thing to have to say."),
        ]
        func heard(
            _ lines: [TranscriptionSegment], english: [Range<Double>]
        ) async throws -> (out: [TranscriptionSegment], engine: MixEngine) {
            let engine = MixEngine(english: english)
            let out = try await LanguageSwitches.heard(
                lines, in: audio, decodedAs: "en", among: ["it", "en"], hearsLines: false, bounds: (69, nil), options: options,
                detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
            )
            return (out, engine)
        }
        let english = try await heard(lines, english: [70..<96])
        #expect(english.out.map(\.text) == [lines[0].text, " Sorry, can you say that again?", lines[1].text])
        #expect(await english.engine.decodes.map(\.language) == ["en"])
        #expect(english.out[1].start >= 80 && english.out[1].end <= 89)

        let unclear = try await heard(lines, english: [70..<80, 81..<84.5, 89..<96])
        #expect(unclear.out.map(\.text) == lines.map(\.text))
        #expect(await unclear.engine.detections == 1)
        #expect(await unclear.engine.decodes.isEmpty)

        var written = lines
        written[0].text = " It had been planned. Sorry, can you say that"
        let again = try await heard(written, english: [70..<96])
        #expect(again.out.map(\.text) == written.map(\.text))
        #expect(await again.engine.decodes.count == 1)
    }

    /// cs-it-en live on the rig: the Italian line after a skipped English turn started 1–2 s into its own speech, and the
    /// English decode of the stretch, handed those first Italian words too, came out as "Anything?".
    @Test("a skipped turn is decoded without the first words of the line after it")
    func skippedTurnStopsAtTheNextLinesSpeech() async throws {
        let audio = speech(seconds: 130, pauses: [0..<100, 105.2..<106.6, 113.7..<114.5, 126..<130])
        func heard(nextStart: Float) async throws -> (out: [String], engine: MixEngine) {
            let lines = [
                TranscriptionSegment(start: 100, end: 104.4, text: " del paziente per evitare che altri possano infettarsi."),
                TranscriptionSegment(start: nextStart, end: 125.7, text: " Inizialmente lo show era andato in onda."),
            ]
            let engine = MixEngine(english: [106.6..<113.7])
            let out = try await LanguageSwitches.heard(
                lines, in: audio, decodedAs: "it", among: ["it", "en"], hearsLines: false, bounds: (99, nil), options: options,
                detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
            )
            return (out.map(\.text), engine)
        }
        for nextStart: Float in [115.4, 116.4] {
            let late = try await heard(nextStart: nextStart)
            #expect(late.out[1] == " Sorry, can you say that again?")
            let english = await late.engine.decodes.filter { $0.language == "en" }
            #expect(english.count == 1 && english.allSatisfy { $0.first >= 104.4 && $0.last < 114.5 })
        }

        let opening = TurnChange.voiceRunning(into: 116.4, from: 104.4, in: audio, longest: LanguageSwitches.lateLineStart)
        #expect(opening.map { abs($0 - 114.1) < 0.1 } == true)
        #expect(TurnChange.voiceRunning(into: 114.3, from: 104.4, in: audio, longest: LanguageSwitches.lateLineStart) == nil)
        let unpaused = speech(seconds: 130, pauses: [0..<100, 105.2..<106.6, 126..<130])
        #expect(TurnChange.voiceRunning(into: 116.4, from: 104.4, in: unpaused, longest: LanguageSwitches.lateLineStart) == nil)
    }

    /// cs-it-en-short live, out of doubt: a line from 20.6 s opened with "Sorry, can you say that again?" and wrote only
    /// the Italian after it.
    @Test("out of doubt, a line's opening is heard, and a remark in another language there comes back")
    func remarkOutOfDoubtComesBack() async throws {
        let audio = speech(seconds: 100, pauses: [0..<70, 72.5..<73.5, 85..<86, 96..<100])
        let written = " Se attraversate il mar Baltico settentrionale in inverno, controllate l'ubicazione della cabina."
        let lines = [TranscriptionSegment(start: 70, end: 85, text: written)]
        func heard(english: [Range<Double>], lines: [TranscriptionSegment]) async throws -> (out: [String], engine: MixEngine) {
            let engine = MixEngine(english: english)
            let out = try await LanguageSwitches.heard(
                lines, in: audio, decodedAs: "it", among: ["it", "en"], hearsLines: false, bounds: (Double(lines[0].start), nil),
                options: options,
                detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
            )
            return (out.map(\.text), engine)
        }
        let remark = try await heard(english: [70..<72.5], lines: lines)
        #expect(remark.out == [" Sorry, can you say that again?", remarkLine.text])
        #expect(await remark.engine.detections == 1)
        #expect(await remark.engine.decodes.map(\.language) == ["en", "it"])

        let italian = try await heard(english: [], lines: lines)
        #expect(italian.out == [written])
        #expect(await italian.engine.decodes.isEmpty)

        // On the rig the line opened with the end of the Italian turn before the remark, and paused longest much later.
        let late = speech(seconds: 100, pauses: [0..<70, 71..<72, 75..<76, 88..<90, 96..<100])
        let swallowed = TranscriptionSegment(
            start: 70, end: 96, text: written + " Si può fare il bagno in modo sicuro, e lo spazio Schengen funziona come un unico paese."
        )
        let engine = MixEngine(english: [72..<75])
        let opened = try await LanguageSwitches.heard(
            [swallowed], in: late, decodedAs: "it", among: ["it", "en"], hearsLines: false, bounds: (70, nil), options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(opened.map(\.text) == [" Sorry, can you say that again?", remarkLine.text])
        #expect(await engine.detections == 1)

        let short = [86..<89.5, 89.5..<93, 93..<96].map {
            TranscriptionSegment(start: Float($0.lowerBound), end: Float($0.upperBound), text: remarkLine.text)
        }
        let bounded = try await heard(english: [], lines: short)
        #expect(bounded.out.count == 3)
        #expect(await bounded.engine.detections == LanguageSwitches.shortTurnsOutOfDoubt)
    }

    /// cs-it-en-short on the rig: an English decode wrote "Sorry, can you say that again?" over 21.4–45.4 s, the remark
    /// and 15 s of the Italian turn after it.
    @Test("out of doubt, a line with far fewer words than its voice is heard like a doubtful one, and its turns come back")
    func sparseLineOutOfDoubtComesBack() async throws {
        let audio = speech(seconds: 100, pauses: [0..<70, 72.5..<73.5, 96..<100])
        let line = TranscriptionSegment(start: 70, end: 96, text: " Sorry, can you say that again?")
        #expect(LanguageSwitches.isSparse(line, in: audio, sampleRate: rate))
        let engine = MixEngine(english: [70..<72.5])
        let out = try await LanguageSwitches.heard(
            [line], in: audio, decodedAs: "en", among: ["it", "en"], hearsLines: false, bounds: (70, nil), options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == [line.text, " Si tratta di spiagge adatte alle famiglie."])
        #expect(await engine.decodes.map(\.language) == ["en", "it"])
        var written = line
        written.text = " Sorry, can you say that again? Se attraversate il mar Baltico settentrionale in inverno, controllate"
            + " l'ubicazione della cabina, dal momento che il ghiaccio fa rumore."
        #expect(!LanguageSwitches.isSparse(written, in: audio, sampleRate: rate))
    }

    @Test("a check decodes at most two skipped stretches in the decode's own language")
    func skippedOwnTurnsAreBounded() async throws {
        let audio = speech(seconds: 100, pauses: [0..<60, 64..<65, 70..<71, 75..<76, 80..<81, 85..<86, 90..<91, 96..<100])
        let lines = [60..<64, 71..<75, 81..<85, 91..<96].map {
            TranscriptionSegment(start: Float($0.lowerBound), end: Float($0.upperBound), text: " It had been planned.")
        }
        let engine = MixEngine(english: [60..<96])
        let out = try await LanguageSwitches.heard(
            lines, in: audio, decodedAs: "en", among: ["it", "en"], hearsLines: false, bounds: (59, nil), options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.count == lines.count + LanguageSwitches.skippedOwnTurns)
        #expect(await engine.detections == 3 + LanguageSwitches.shortTurnsOutOfDoubt)
        #expect(await engine.decodes.count == LanguageSwitches.skippedOwnTurns)
    }

    @Test("a turn is heard ahead once speech goes on past its pause, and not before")
    func finishedTurnNeedsSpeechAfterItsPause() {
        let turn = TurnChange.finishedTurn(in: speech(seconds: 7, pauses: [0..<0.5, 2.9..<3.25]), from: 0)
        #expect(turn.map { $0.lowerBound == 0 && abs(Double($0.upperBound) / Double(rate) - 3.05) < 0.06 } == true)
        #expect(TurnChange.finishedTurn(in: speech(seconds: 7, pauses: [0..<0.5, 2.9..<7]), from: 0) == nil)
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
