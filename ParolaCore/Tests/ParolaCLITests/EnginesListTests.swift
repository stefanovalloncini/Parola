import Foundation
import Testing
import ParolaCore
@testable import parola

@Suite("parola engines list")
struct EnginesListTests {
    @Test("Apple Speech, Whisper and Parakeet are listed with word timestamps")
    func wordTimestampColumnMatchesTheEngines() async {
        let rows = await Engines.List().engineRows()
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })

        #expect(byID[.whisperKit]?.cells == ["WhisperKit", "All", "yes", "yes", "yes", "yes"])
        #expect(byID[.parakeet]?.cells == ["Parakeet", "25 languages", "no", "no", "yes", "yes"])
        #expect(byID[.appleSpeech]?.cells == ["Apple Speech", "All", "no", "no", "yes", "yes"])
    }
}
