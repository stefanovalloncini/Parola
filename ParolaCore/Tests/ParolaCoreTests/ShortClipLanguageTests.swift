import Foundation
import os
import Testing
@preconcurrency import WhisperKit
@testable import ParolaCore

@Suite("Short clip language")
struct ShortClipLanguageTests {
    private static let speaks: Set<String> = ["en", "it"]

    private static func decoding(_ written: [String: (text: String, logprob: Float)], asked: OSAllocatedUnfairLock<[String]>)
        -> ShortClipLanguage.Decode {
        { language in
            asked.withLock { $0.append(language) }
            guard let line = written[language] else { return [] }
            return [TranscriptionSegment(start: 0, end: 3, text: line.text, tokens: [1, 2, 3], avgLogprob: line.logprob)]
        }
    }

    @Test("an unsure reading of a language nobody here speaks gives way to the spoken one the clip is heard in")
    func unsureForeignReadingGivesWay() async {
        let asked = OSAllocatedUnfairLock(initialState: [String]())
        let decode = Self.decoding(["en": (" -", -0.7), "it": (" Sì, va bene, ci vediamo domani.", -0.74)], asked: asked)
        let picked = await ShortClipLanguage.checked(
            .assumed("sk"), readings: [WhisperLanguageReading(language: "sk", confidence: 0.27)], isShort: true,
            speaks: Self.speaks, decode: decode
        )
        #expect(picked == .assumed("it"))
        let languages = asked.withLock { $0 }
        #expect(languages == ["en", "it"])

        let both = Self.decoding(["en": (" We should leave now.", -0.6), "it": (" E poi.", -1.3)], asked: asked)
        let twoReadings = await ShortClipLanguage.checked(
            .detected("ar"),
            readings: [WhisperLanguageReading(language: "en", confidence: 0.36), WhisperLanguageReading(language: "ar", confidence: 0.6)],
            isShort: true, speaks: Self.speaks, decode: both
        )
        #expect(twoReadings == .assumed("en"))
    }

    @Test("a spoken language, a sure reading, a long recording or a clip no language writes words for keep the probe's pick")
    func probePickStands() async {
        let asked = OSAllocatedUnfairLock(initialState: [String]())
        let decode = Self.decoding(["en": (" Thank you.", -0.2), "it": (" ...", -0.3)], asked: asked)
        let unsure = [WhisperLanguageReading(language: "sk", confidence: 0.27)]
        let spoken = await ShortClipLanguage.checked(
            .assumed("it"), readings: [WhisperLanguageReading(language: "it", confidence: 0.3)], isShort: true,
            speaks: Self.speaks, decode: decode
        )
        let sure = await ShortClipLanguage.checked(
            .detected("de"), readings: [WhisperLanguageReading(language: "de", confidence: 0.93)], isShort: true,
            speaks: Self.speaks, decode: decode
        )
        let long = await ShortClipLanguage.checked(.assumed("sk"), readings: unsure, isShort: false, speaks: Self.speaks, decode: decode)
        let none = await ShortClipLanguage.checked(.assumed("sk"), readings: unsure, isShort: true, speaks: Self.speaks, decode: decode)
        let nobody = await ShortClipLanguage.checked(.assumed("sk"), readings: unsure, isShort: true, speaks: [], decode: decode)
        #expect(spoken == .assumed("it"))
        #expect(sure == .detected("de"))
        #expect(long == .assumed("sk"))
        #expect(none == .assumed("sk"))
        #expect(nobody == .assumed("sk"))
        let languages = asked.withLock { $0 }
        #expect(languages == ["en", "it"], "only the clip with no words in any spoken language was decoded")
    }
}
