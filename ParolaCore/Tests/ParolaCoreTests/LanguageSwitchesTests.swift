import Foundation
import Testing
@preconcurrency import WhisperKit
@testable import ParolaCore

private let rate = WhisperKit.sampleRate

/// Each sample holds its own time, so a fake engine can tell which stretch of the file it was handed.
private func clock(seconds: Double) -> [Float] {
    (0..<Int(seconds * Double(rate))).map { Float($0) / Float(rate) }
}

private func startOf(_ window: [Float]) -> Double { Double(window.first ?? 0) }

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
        #expect(decodes.map(\.language) == ["it", "it"])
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
