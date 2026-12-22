import Foundation
import Testing
import CoreML
import os
@preconcurrency import WhisperKit
@testable import ParolaCore

private let rate = WhisperKit.sampleRate

/// Each sample holds its own time, so a fake engine can tell which stretch of the file it was handed.
private func clock(seconds: Double) -> [Float] {
    (0..<Int(seconds * Double(rate))).map { Float($0) / Float(rate) }
}

/// A pause still holds its time, negative and 60 dB down, so it reads as quiet.
private func clock(seconds: Double, pauses: [Range<Double>]) -> [Float] {
    clock(seconds: seconds).map { time in pauses.contains { $0.contains(Double(time)) } ? -time / 1000 : time }
}

private func time(_ sample: Float) -> Double { Double(sample < 0 ? -sample * 1000 : sample) }

private func startOf(_ window: [Float]) -> Double { time(window.first ?? 0) }

/// cs-it-en from the bench, pinned to English: Italian turns came back translated, then in Italian with no case.
private let pinnedToEnglish: [TranscriptionSegment] = [
    .init(start: 0, end: 6, text: " The series of buildings that form the skyline of Hong Kong is"),
    .init(start: 6, end: 15, text: " been compared to a bright light graph, even more evident because it is covered by the water of Victoria Harbour."),
    .init(start: 15, end: 27, text: " The Brahmin gave himself up as lost, but again, he prayed the tiger to have patience and let him ask the opinion of the sixth judge."),
    .init(start: 73.9, end: 84.7, text: " per godere delle viste migliori di hong kong abbandonate l'isola e visitate il water fronte di colons di front"),
    .init(start: 84.7, end: 91.8, text: " wilder was rather surly after the ladies had floated away from the scene and he drank his liquor doggedly"),
]

/// Where the reference has Italian speech.
private let italianTurns: [ClosedRange<Double>] = [0.6...14.6, 73.7...84.8]

private actor Engine {
    var detections: [Double] = []
    var decodes: [(start: Double, language: String?)] = []

    func detect(_ window: [Float]) -> [String: Double] {
        let start = startOf(window)
        detections.append(start)
        let italian = italianTurns.contains { $0.contains(start + 1) }
        return italian ? ["it": 0.93, "en": 0.04, "es": 0.01] : ["en": 0.96, "it": 0.02]
    }

    func decode(_ window: [Float], _ options: DecodingOptions) -> [TranscriptionSegment] {
        let start = startOf(window)
        decodes.append((start, options.language))
        let length = Float(window.count) / Float(rate)
        let text = start < 20
            ? " La serie di edifici che formano lo skyline di Hong Kong è stata paragonata a un grafico a barre luminoso."
            : " Per godere delle viste migliori di Hong Kong, abbandonate l'isola e visitate il waterfront di Kowloon."
        return [TranscriptionSegment(start: 0, end: length, text: text)]
    }
}

private actor EnglishEngine {
    var detections: [Double] = []

    func detect(_ window: [Float]) -> [String: Double] {
        detections.append(startOf(window))
        return ["en": 0.95, "it": 0.03]
    }
}

/// A turn in Italian from 230 s to 270 s of a file otherwise in English.
private actor DeepTurnEngine {
    static let italian = 230.0..<270.0
    static let italianText = " Una frase detta in italiano."
    var detections: [Double] = []
    var decodes: [(start: Double, language: String?)] = []

    func detect(_ window: [Float]) -> [String: Double] {
        let start = startOf(window)
        detections.append(start)
        return Self.italian.contains(start + 1) ? ["it": 0.93, "en": 0.04] : ["en": 0.95, "it": 0.03]
    }

    func decode(_ window: [Float], _ options: DecodingOptions) -> [TranscriptionSegment] {
        decodes.append((startOf(window), options.language))
        return [TranscriptionSegment(start: 0, end: Float(window.count) / Float(rate), text: Self.italianText)]
    }
}

@Suite("A file that changes language")
struct LanguageSwitchesTests {
    private let options = WhisperKitTranscriber.decodingOptions(for: TranscriptionOptions(), pin: (language: "en", detectLanguage: false))

    @Test("the turns in another language are decoded again in it, the pinned language's lines stay")
    func italianTurnsComeBackInItalian() async throws {
        let engine = Engine()
        let out = try await LanguageSwitches.redecoded(
            pinnedToEnglish, in: clock(seconds: 100), pinned: "en", options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.map { $0.text.hasPrefix(" La serie") || $0.text.hasPrefix(" Per godere") } == [true, false, true, false])
        #expect(out[1].text.hasPrefix(" The Brahmin"))
        #expect(out[0].start == 0 && abs(out[2].start - 72.9) < 0.01)
        let decodes = await engine.decodes
        #expect(decodes.map(\.language) == ["it", "en", "it", "en"], "each turn is weighed against its audio decoded in English")
    }

    @Test("a short turn that came out translated is heard from its window and decoded again in its language")
    func translatedShortTurnComesBack() async throws {
        let engine = MeetingEngine()
        let out = try await LanguageSwitches.redecoded(
            meetingLines, in: clock(seconds: 50), pinned: "en", windows: meetingWindows, speaks: ["en", "it"], options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == [
            meetingLines[0].text, meetingLines[1].text,
            " Il test breve comincia adesso. Parola deve scrivere ogni parola di questa frase.",
            meetingLines[4].text, meetingLines[5].text,
        ])
        #expect(await engine.decodes.map(\.language) == ["it", "en"])
        #expect(await engine.detections.count == 5, "the lines of the clean window are never heard")
    }

    @Test("a file in one language costs no audio detection")
    func singleLanguageIsLeftAlone() async throws {
        let engine = Engine()
        let english = Array(pinnedToEnglish[1...2]) + [pinnedToEnglish[4]]
        let out = try await LanguageSwitches.redecoded(
            english, in: clock(seconds: 100), pinned: "en", options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == english.map(\.text))
        #expect(await engine.detections.isEmpty)
    }

    @Test("lines are heard only within a reach of speech from a turn heard in another language, and the check counts up")
    func onlyLinesNearATurnAreHeard() async throws {
        let engine = Engine()
        let lines = [
            TranscriptionSegment(start: 0.6, end: 14.6, text: " la serie di edifici che formano lo skyline di hong kong è stata paragonata"),
            pinnedToEnglish[2],
            TranscriptionSegment(start: 27, end: 40, text: " Wilder was rather surly after the ladies had floated away from the scene."),
            TranscriptionSegment(start: 40, end: 55, text: " He drank his liquor doggedly, and said nothing more about it."),
            TranscriptionSegment(start: 55, end: 70, text: " At best he would get off with a Scotch verdict of not proven."),
        ]
        let reports = OSAllocatedUnfairLock(initialState: [Double]())
        let out = try await LanguageSwitches.redecoded(
            lines, in: clock(seconds: 80), pinned: "en", options: options,
            progress: { fraction in reports.withLock { $0.append(fraction) } },
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.first?.text.hasPrefix(" La serie") == true)
        #expect(out.dropFirst().map(\.text) == lines.dropFirst().map(\.text))
        let detections = await engine.detections
        #expect(detections.count == 4)
        #expect(detections.allSatisfy { $0 < 55 }, "the last line is past the reach of the Italian turn")
        let counted = reports.withLock { $0 }
        #expect(counted.first == 0 && counted.last == 1 && counted == counted.sorted())
    }

    @Test("a file with nothing in doubt never enters the check")
    func nothingInDoubtReportsNoCheck() async throws {
        let engine = Engine()
        let reports = OSAllocatedUnfairLock(initialState: 0)
        _ = try await LanguageSwitches.redecoded(
            pinnedToEnglish[1...2].map { $0 }, in: clock(seconds: 40), pinned: "en",
            windows: [WindowLanguages.Heard(text: pinnedToEnglish[1].text, probabilities: ["en": 0.99])], speaks: ["en", "it"],
            options: options, progress: { _ in reports.withLock { $0 += 1 } },
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(reports.withLock { $0 } == 0)
    }

    @Test("the check enters its own stage once and counts on the recording's seconds")
    func checkReportsItsStage() {
        let stages = OSAllocatedUnfairLock(initialState: [TranscribeStage]())
        let seconds = OSAllocatedUnfairLock(initialState: [Double]())
        let handlers = TranscribeHandlers(
            onProgress: { value in seconds.withLock { $0.append(value) } },
            onStage: { stage in stages.withLock { $0.append(stage) } }
        )
        let progress = WhisperKitTranscriber.stageProgress(.checkingLanguages, of: clock(seconds: 10), handlers: handlers)
        progress?(0)
        progress?(0.5)
        progress?(1)
        #expect(stages.withLock { $0 } == [.checkingLanguages])
        #expect(seconds.withLock { $0 }.map { ($0 * 10).rounded() / 10 } == [0, 5, 10])
        #expect(WhisperKitTranscriber.stageProgress(.checkingLanguages, of: clock(seconds: 10), handlers: TranscribeHandlers()) == nil)
        let progressOnly = TranscribeHandlers(onProgress: { value in seconds.withLock { $0.append(value) } })
        #expect(WhisperKitTranscriber.stageProgress(.checkingLanguages, of: clock(seconds: 10), handlers: progressOnly) == nil,
                "a run that can't name the stage would see its progress start again from zero")
    }

    @Test("a check that hears no switch still counts up to the end")
    func checkWithNoSwitchEndsAtOne() async throws {
        let engine = Engine()
        let lines = [pinnedToEnglish[2], pinnedToEnglish[4]]
        let window = WindowLanguages.Heard(text: lines.map(\.text).joined(), probabilities: ["en": 0.65, "it": 0.27])
        let reports = OSAllocatedUnfairLock(initialState: [Double]())
        let out = try await LanguageSwitches.redecoded(
            lines, in: clock(seconds: 100), pinned: "en", windows: [window], speaks: ["en", "it"], options: options,
            progress: { fraction in reports.withLock { $0.append(fraction) } },
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == lines.map(\.text))
        #expect(await engine.detections.count == 2)
        let counted = reports.withLock { $0 }
        #expect(counted.first == 0 && counted.last == 1 && counted == counted.sorted())
    }

    @Test("a file in doubt throughout makes only the detects its budget allows, in every fifth of the file")
    func doubtThroughoutHearsWithinItsBudget() async throws {
        let engine = EnglishEngine()
        let lines = Self.doubtfulTalk
        let out = try await LanguageSwitches.redecoded(
            lines, in: clock(seconds: 300), pinned: "en", windows: [Self.doubtfulWindow(of: lines)], speaks: ["en", "it"],
            options: options, detect: { await engine.detect($0) }, decode: { _, _ in [] }
        )
        #expect(out.map(\.text) == lines.map(\.text))
        let detections = await engine.detections
        #expect(Double(detections.count) <= LanguageSwitches.WindowBudget(seconds: 300).total)
        #expect(detections.count < lines.count / 3)
        for fifth in 0..<5 {
            #expect(detections.contains { Int($0 / 60) == fifth }, "no detect in fifth \(fifth): \(detections)")
        }
    }

    @Test("a turn in another language deep into a file in doubt throughout is still heard and decoded again")
    func deepTurnInADoubtfulFileComesBack() async throws {
        let engine = DeepTurnEngine()
        let lines = Self.doubtfulTalk
        let out = try await LanguageSwitches.redecoded(
            lines, in: clock(seconds: 300), pinned: "en", windows: [Self.doubtfulWindow(of: lines)], speaks: ["en", "it"],
            options: options, detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        let decodes = await engine.decodes
        #expect(decodes.contains { $0.language == "it" && DeepTurnEngine.italian.contains($0.start + 1) })
        #expect(out.contains { $0.text == DeepTurnEngine.italianText && DeepTurnEngine.italian.contains(Double($0.start) + 1) })
        #expect(Double(await engine.detections.count) <= LanguageSwitches.WindowBudget(seconds: 300).total)
    }

    /// Lines of English 4.5 s long from 10 s to 300 s, every one in a window unsure of its language.
    private static let doubtfulTalk = (0..<58).map {
        TranscriptionSegment(start: 10 + Float($0) * 5, end: 14.5 + Float($0) * 5, text: " Line \($0) of a long English talk goes on and on.")
    }

    private static func doubtfulWindow(of lines: [TranscriptionSegment]) -> WindowLanguages.Heard {
        WindowLanguages.Heard(text: lines.map(\.text).joined(), probabilities: ["en": 0.65, "it": 0.27])
    }

    @Test("a line past the reach stays in the pinned language, though the line before it took another")
    func linesPastTheReachKeepThePinnedLanguage() async throws {
        let engine = UnclearEngine()
        let lines = [
            TranscriptionSegment(start: 0.6, end: 14.6, text: " la serie di edifici che formano lo skyline di hong kong è stata paragonata"),
            TranscriptionSegment(start: 15, end: 35, text: " The Brahmin gave himself up as lost, but again he prayed the tiger."),
            TranscriptionSegment(start: 35, end: 55, text: " Wilder was rather surly after the ladies had floated away from the scene."),
            TranscriptionSegment(start: 55, end: 70, text: " At best he would get off with a Scotch verdict of not proven."),
        ]
        let out = try await LanguageSwitches.redecoded(
            lines, in: clock(seconds: 80), pinned: "en", options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(await engine.detections.count == 3)
        #expect(await engine.decodes.map(\.language) == ["it", "en", "it", "en", "it", "en"], "unclear lines take the turn before them")
        #expect(out.last?.text == lines[3].text)
    }

    @Test("a line that only reads as another language, over audio in the pinned one, changes nothing")
    func textAloneIsNotEnough() async throws {
        let engine = Engine()
        let quoted = [
            TranscriptionSegment(start: 20, end: 27, text: " The Brahmin gave himself up as lost, but again,"),
            TranscriptionSegment(start: 27, end: 33, text: " e poi ha detto che non sarebbe tornato prima di sera"),
        ]
        let out = try await LanguageSwitches.redecoded(
            quoted, in: clock(seconds: 40), pinned: "en", options: options,
            detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == quoted.map(\.text))
        #expect(await engine.detections == [27])
        #expect(await engine.decodes.isEmpty)
    }
}

/// The rig meeting with tiny, pinned to English: the Me track's Italian turn (34–38.5 s) came out as English nobody said,
/// so no line reads as Italian; the window it sat in was heard en 0.65.
private let meetingLines: [TranscriptionSegment] = [
    .init(start: 25, end: 29, text: " Finance thinks we could cover app of a different travel stays flat."),
    .init(start: 32, end: 34, text: " On hiring, we still need more engines."),
    .init(start: 34, end: 36, text: " It's a private coming chadais."),
    .init(start: 36, end: 38, text: " But all the day we streamed in Paradequista."),
    .init(start: 38, end: 41, text: " And we should send an offer early next week."),
    .init(start: 42.1, end: 45.9, text: " Finally, the office move."),
]

private let meetingWindows: [WindowLanguages.Heard] = [
    .init(
        text: " Let's start with the budget. Finance thinks we could cover app of a different travel stays flat. On hiring, we still need more engines. It's a private coming chadais. But all the day we streamed in Paradequista. And we should send an offer early next week.",
        probabilities: ["en": 0.65, "it": 0.27, "es": 0.05]
    ),
    .init(text: " Finally, the office move. The new building is ready in the middle of the month,", probabilities: ["en": 0.99]),
]

/// Italian over the first turn, too unclear to tell from 14 s to 55 s, English after.
private actor UnclearEngine {
    var detections: [Double] = []
    var decodes: [(start: Double, language: String?)] = []

    func detect(_ window: [Float]) -> [String: Double] {
        let start = startOf(window)
        detections.append(start)
        if start < 14 { return ["it": 0.93, "en": 0.04] }
        return start < 55 ? ["en": 0.4, "it": 0.35] : ["en": 0.96]
    }

    func decode(_ window: [Float], _ options: DecodingOptions) -> [TranscriptionSegment] {
        decodes.append((startOf(window), options.language))
        return [TranscriptionSegment(start: 0, end: Float(window.count) / Float(rate), text: " Una frase in italiano.")]
    }
}

private actor MeetingEngine {
    var detections: [Double] = []
    var decodes: [(start: Double, language: String?)] = []

    func detect(_ window: [Float]) -> [String: Double] {
        let start = startOf(window)
        detections.append(start)
        return (33.9...37.9).contains(start) ? ["it": 0.9, "es": 0.05] : ["en": 0.97]
    }

    func decode(_ window: [Float], _ options: DecodingOptions) -> [TranscriptionSegment] {
        decodes.append((startOf(window), options.language))
        let length = Float(window.count) / Float(rate)
        return [TranscriptionSegment(start: 0, end: length, text: " Il test breve comincia adesso. Parola deve scrivere ogni parola di questa frase.")]
    }
}

/// The live take of cs-it-en: the decode over 8.7–28.9 s came out in Italian and translated the English turn at
/// 15.8–26.8 s; the next held line started at 23.1 s. The take pauses before the English turn.
private let liveTake = clock(seconds: 30, pauses: [13.3..<15.8])
private let liveDecodedInItalian: [TranscriptionSegment] = [
    .init(start: 8.7, end: 13.3, text: " ancora più evidente perché è incorniciato dalle acque del Victoria Harbour."),
    .init(start: 16.3, end: 19.0, text: " Il brahmin si è riuscito a fare come scelto,"),
    .init(start: 19.7, end: 20.4, text: " ma ancora,"),
    .init(start: 21.0, end: 23.1, text: " ha pregato il tigre per avere pazienza"),
]

private actor LiveEngine {
    var detections: [Double] = []
    var decodes: [(start: Double, end: Double, language: String?)] = []
    let englishCertainty: Double

    init(englishCertainty: Double = 1.0) {
        self.englishCertainty = englishCertainty
    }

    /// A line is heard over the pause before it too, so the window's middle tells which turn it holds.
    func detect(_ window: [Float]) -> [String: Double] {
        let start = startOf(window)
        detections.append(start)
        return (15.8...26.8).contains((start + time(window.last ?? 0)) / 2) ? ["en": englishCertainty] : ["it": 0.99]
    }

    func decode(_ window: [Float], _ options: DecodingOptions) -> [TranscriptionSegment] {
        let start = startOf(window)
        let length = Float(window.count) / Float(rate)
        decodes.append((start, start + Double(length), options.language))
        return [TranscriptionSegment(start: 0, end: length, text: " The Brahmin gave himself up as lost, but again he prayed the tiger to have patience")]
    }
}

@Suite("A live take that changes language")
struct LiveLanguageSwitchesTests {
    private let options = DecodingOptions(language: nil, detectLanguage: true)

    @Test("a translated line is decoded again in the language it was spoken in, up to the next held line")
    func translatedLineComesBackInItsLanguage() async throws {
        let engine = LiveEngine()
        let out = try await LanguageSwitches.heard(
            liveDecodedInItalian, in: liveTake, decodedAs: "it", among: ["it", "en"], bounds: (before: 8.7, after: 23.1),
            options: options, detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == [liveDecodedInItalian[0].text, " The Brahmin gave himself up as lost, but again he prayed the tiger to have patience"])
        let decodes = await engine.decodes
        #expect(decodes.count == 1)
        #expect(decodes.first?.language == "en")
        #expect(abs((decodes.first?.start ?? 0) - 15.3) < 0.01 && abs((decodes.first?.end ?? 0) - 23.1) < 0.01)
        #expect(abs(Double(out[1].start) - 15.3) < 0.01 && abs(Double(out[1].end) - 23.1) < 0.01)
        #expect(await engine.detections.count == 3)
    }

    @Test("a line heard only faintly as another language prints as decoded")
    func faintHearingChangesNothing() async throws {
        let engine = LiveEngine(englishCertainty: 0.6)
        let out = try await LanguageSwitches.heard(
            liveDecodedInItalian, in: liveTake, decodedAs: "it", among: ["it", "en"], bounds: (before: 8.7, after: 23.1),
            options: options, detect: { await engine.detect($0) }, decode: { await engine.decode($0, $1) }
        )
        #expect(out.map(\.text) == liveDecodedInItalian.map(\.text))
        #expect(await engine.decodes.isEmpty)
    }

    @Test("decodes that came out in another language over the same unprinted audio put the next lines in doubt, once")
    func earlierDecodesInAnotherLanguageCount() {
        // cs-it-en live at 69.5 s: four decodes in Italian, then a sure English one that confirmed the Italian turn translated.
        let sure = [WindowLanguages.Heard(text: " Something's been taken out of my portmanteau. To enjoy the best views", probabilities: ["en": 0.97])]
        var heard = StreamingTranscriptionSession.HeardDecodes(speaks: ["en", "it"])
        heard.decoded("it", text: " È stato tolto qualcosa", windows: [])
        heard.decoded("it", text: " È stato tolto qualcosa dal mio baule.", windows: [])
        heard.decoded("en", text: sure[0].text, windows: sure)
        #expect(heard.confirming(as: "en") == ["en", "it"])
        heard.decoded("en", text: sure[0].text, windows: sure)
        #expect(heard.confirming(as: "en") == nil)
    }

    @Test("windows go with the next lines that print; a turn heard ahead of them, only in doubt, stays for the lines after")
    func heardWindowsGoWithTheNextPrint() {
        let placed = WindowLanguages.Heard(text: " Let me check the numbers first.", probabilities: ["en": 0.95], inTake: 0...3.4)
        let unplaced = WindowLanguages.Heard(text: placed.text, probabilities: ["en": 0.95])
        var heard = StreamingTranscriptionSession.HeardDecodes(speaks: ["en", "it"])
        heard.decoded("en", text: placed.text, windows: [placed, placed, unplaced])
        #expect(heard.hearingAhead(from: 0) == nil)
        heard.decoded("it", text: " Poi controllo i numeri del mese.", windows: [])
        #expect(heard.hearingAhead(from: 0) == 0)
        let ahead = WindowLanguages.Heard(text: "", probabilities: ["it": 0.9], inTake: 3.1...6.2)
        heard.heardAhead(ahead)
        #expect(heard.hearingAhead(from: 0) == 6.2)
        #expect(heard.printing(through: 3) == [placed, ahead])
        #expect(heard.printing(through: 6.5) == [ahead])
        #expect(heard.printing(through: 6.5).isEmpty)
    }

    @Test("a decode that came out as a word or two puts nothing in doubt")
    func nearlyEmptyDecodeCountsForNothing() {
        // it-short dictated and stopped at once: the first second came out empty and English, then every decode was a
        // sure Italian, and the Stop heard both lines for their language before printing them as they were.
        let sure = [WindowLanguages.Heard(text: " Il test breve comincia adesso.", probabilities: ["it": 0.98])]
        var heard = StreamingTranscriptionSession.HeardDecodes(speaks: ["en", "it"])
        heard.decoded("en", text: "", windows: [])
        heard.decoded("en", text: " Grazie.", windows: [])
        heard.decoded("it", text: sure[0].text, windows: sure)
        #expect(heard.confirming(as: "it") == nil)
    }

    @Test("a decode is labelled with the language heard over most of its audio, not its last window's")
    func decodeLanguageIsItsLongestWindows() {
        // cs-it-en-short live: a decode over 20.6–51.9 s wrote Italian, and its last 1.3 s of a window came out Russian.
        let windows = [
            WindowLanguages.Heard(text: " Se attraversate il mar baltico", probabilities: ["it": 0.97, "en": 0.03], inTake: 20.6...50.6),
            WindowLanguages.Heard(text: " Se attraversate il mar baltico", probabilities: ["ru": 0.71, "uk": 0.06], inTake: 50.6...51.9),
        ]
        #expect(StreamingTranscriptionSession.language(heardOver: windows) == "it")
        #expect(StreamingTranscriptionSession.language(heardOver: []) == nil)
    }

    @Test("with no text to show a turn, a line is only taken for a language the person reads")
    func onlyTheirLanguagesWithoutText() {
        // aug/en-ls-1.cafe, pinned to English: cafe noise heard as Arabic, and the line at 154 s came out in Arabic.
        let noisy = WindowLanguages.Heard(text: " Then he kissed the eunuch's head and spake him fair till he went away.", probabilities: ["en": 0.55, "ar": 0.3, "it": 0.05])
        #expect(LanguageSwitches.doubtful([noisy], decodedAs: "en", speaks: ["en", "it"]) == ["en", "it"])
        #expect(LanguageSwitches.doubtful([noisy], decodedAs: "en", speaks: ["en"]) == nil)
        var heard = StreamingTranscriptionSession.HeardDecodes(speaks: ["en", "it"])
        heard.decoded("ar", text: " Then he kissed the eunuch's head", windows: [])
        heard.decoded("en", text: noisy.text, windows: [])
        #expect(heard.confirming(as: "en") == nil)
    }

    @Test("only a window heard as another language, or unsure of its own, has its lines heard, among the languages it gave a share")
    func onlyDoubtfulWindowsAreHeard() {
        // The rig meeting with tiny, pinned to English: the window over the Me track's Italian turn, and a clean one.
        let overItalian = WindowLanguages.Heard(text: " It's a private coming chadais.", probabilities: ["en": 0.65, "it": 0.27, "es": 0.05, "pt": 0.01])
        let clean = WindowLanguages.Heard(text: " Finally, the office move.", probabilities: ["en": 0.99, "it": 0.004])
        #expect(LanguageSwitches.doubtful([clean], decodedAs: "en", speaks: ["en", "it", "es"]) == nil)
        #expect(LanguageSwitches.doubtful([clean, overItalian], decodedAs: "en", speaks: ["en", "it", "es"]) == ["en", "it", "es"])
        let heardAsItalian = WindowLanguages.Heard(text: " On hiring, we still need more engineers", probabilities: ["it": 0.96, "en": 0.03])
        #expect(LanguageSwitches.doubtful([heardAsItalian], decodedAs: "en", speaks: ["en", "it", "es"]) == ["en", "it"])
        // it-fl-2 pinned to Italian: a pause Whisper wrote as a sign-off.
        let pause = WindowLanguages.Heard(text: " Grazie.", probabilities: ["en": 0.21, "it": 0.2, "nn": 0.1])
        #expect(LanguageSwitches.doubtful([pause], decodedAs: "it", speaks: ["en", "it", "es"]) == nil)
    }
}

private struct LanguageStubTokenizer: WhisperTokenizer {
    static let english = 202
    static let italian = 209

    let specialTokens = SpecialTokens.stub
    let allLanguageTokens: Set<Int> = [english, italian]
    func encode(text: String) -> [Int] { [] }
    func decode(tokens: [Int]) -> String { tokens == [Self.english] ? "<|en|>" : tokens == [Self.italian] ? "<|it|>" : "" }
    func convertTokenToId(_ token: String) -> Int? { nil }
    func convertIdToToken(_ id: Int) -> String? { nil }
    func splitToWordTokens(tokenIds: [Int]) -> (words: [String], wordTokens: [[Int]]) { ([], []) }
}

/// A decoder whose one step after start-of-transcript gives Italian twice the logit of English, and which would sample
/// a language at random if asked to.
private final class LanguageStepDecoder: TextDecoding {
    /// Against English's 1: 2 hears Italian at 0.73, 1.5 at 0.62.
    var italianLogit: Float = 2
    var tokenizer: WhisperTokenizer? = LanguageStubTokenizer()
    var isModelMultilingual = true
    var logitsFilters: [any LogitsFiltering]? = []
    var supportsWordTimestamps: Bool { false }
    var logitsSize: Int? { 220 }
    var kvCacheEmbedDim: Int? { 2 }
    var kvCacheMaxSequenceLength: Int? { 4 }
    var windowSize: Int? { 3 }
    var embedSize: Int? { 2 }
    var sampledDetections = 0
    var decoded = DecodingResult.emptyResults

    func predictLogits(_ inputs: any TextDecoderInputType) async throws -> TextDecoderOutputType? {
        let logits = try MLMultiArray(shape: [1, 1, 220], dataType: .float16, initialValue: -10)
        logits[LanguageStubTokenizer.english] = 1
        logits[LanguageStubTokenizer.italian] = NSNumber(value: italianLogit)
        return TextDecoderMLMultiArrayOutputType(logits: logits)
    }

    func decodeText(
        from encoderOutput: any AudioEncoderOutputType, using decoderInputs: any DecodingInputsType, sampler tokenSampler: TokenSampling,
        options decoderOptions: DecodingOptions, callback: TranscriptionCallback?
    ) async throws -> DecodingResult { decoded }

    func detectLanguage(
        from encoderOutput: any AudioEncoderOutputType, using decoderInputs: any DecodingInputsType, sampler tokenSampler: TokenSampling,
        options: DecodingOptions, temperature: FloatType
    ) async throws -> DecodingResult {
        sampledDetections += 1
        return .emptyResults
    }
}

@Suite("A live decode's language across retries")
struct GreedyLanguageDecoderTests {
    @Test("every retry hears the window's language greedily, and the runner-up is kept")
    func retriesHearTheLanguageGreedily() async throws {
        let step = LanguageStepDecoder()
        let heard = WindowLanguages()
        let decoder = GreedyLanguageDecoder(wrapping: step, hearing: .detections(heard))
        let encoded = try MLMultiArray(shape: [1, 2, 1, 3], dataType: .float16, initialValue: 0)
        let inputs = try decoder.prepareDecoderInputs(withPrompt: [SpecialTokens.stub.startOfTranscriptToken])
        let options = DecodingOptions()
        var languages: [String] = []
        for temperature: FloatType in [0, 0.6, 1.0] {
            let sampler = GreedyTokenSampler(temperature: temperature, eotToken: SpecialTokens.stub.endToken, decodingOptions: options)
            let result = try await decoder.detectLanguage(from: encoded, using: inputs, sampler: sampler, options: options, temperature: temperature)
            languages.append(result.language)
        }
        #expect(languages == ["it", "it", "it"])
        #expect(step.sampledDetections == 0)
        let windows = heard.drain()
        #expect(windows.count == 3)
        #expect(abs((windows.first?.probabilities["it"] ?? 0) - 0.731) < 0.01)
        #expect(abs((windows.first?.probabilities["en"] ?? 0) - 0.269) < 0.01)
    }

    @Test("a decode retrying part of a window keeps the window's language unless it hears another clearly")
    func retryKeepsTheWindowsLanguage() async throws {
        let encoded = try MLMultiArray(shape: [1, 2, 1, 3], dataType: .float16, initialValue: 0)
        let options = DecodingOptions()
        func heard(italianLogit: Float, keeping kept: String?) async throws -> String {
            let step = LanguageStepDecoder()
            step.italianLogit = italianLogit
            let decoder = GreedyLanguageDecoder(wrapping: step, keeping: kept)
            let inputs = try decoder.prepareDecoderInputs(withPrompt: [SpecialTokens.stub.startOfTranscriptToken])
            let sampler = GreedyTokenSampler(temperature: 0, eotToken: SpecialTokens.stub.endToken, decodingOptions: options)
            return try await decoder.detectLanguage(from: encoded, using: inputs, sampler: sampler, options: options, temperature: 0).language
        }
        #expect(try await heard(italianLogit: 1.5, keeping: "en") == "en")
        #expect(try await heard(italianLogit: 1.5, keeping: nil) == "it")
        #expect(try await heard(italianLogit: 2, keeping: "en") == "it")
    }

    @Test("a prompt's tokens don't push a window's words off their own times")
    func promptLeavesTheAlignmentInPlace() async throws {
        let encoded = try MLMultiArray(shape: [1, 2, 1, 3], dataType: .float16, initialValue: 0)
        let options = DecodingOptions()
        func rows(afterPrompt prompt: [Int]) async throws -> [Float] {
            let step = LanguageStepDecoder()
            // One row a token, each holding its own number, as the decoder writes them: the prompt's rows first.
            let weights = try MLMultiArray(shape: [6, 2], dataType: .float16, initialValue: 0)
            for row in 0..<6 { for column in 0..<2 { weights[[row, column] as [NSNumber]] = NSNumber(value: row) } }
            step.decoded.cache = DecodingCache(alignmentWeights: weights)
            let decoder = GreedyLanguageDecoder(wrapping: step)
            let inputs = try decoder.prepareDecoderInputs(withPrompt: prompt + [SpecialTokens.stub.startOfTranscriptToken])
            let sampler = GreedyTokenSampler(temperature: 0, eotToken: SpecialTokens.stub.endToken, decodingOptions: options)
            let result = try await decoder.decodeText(from: encoded, using: inputs, sampler: sampler, options: options, callback: nil)
            #expect(weights[[1, 0] as [NSNumber]].floatValue == 1)
            let aligned = try #require(result.cache?.alignmentWeights)
            #expect(aligned.shape == weights.shape)
            return (0..<6).map { aligned[[$0, 1] as [NSNumber]].floatValue }
        }
        #expect(try await rows(afterPrompt: []) == [0, 1, 2, 3, 4, 5])
        #expect(try await rows(afterPrompt: [7, 8]) == [2, 3, 4, 5, 0, 0])
    }
}
