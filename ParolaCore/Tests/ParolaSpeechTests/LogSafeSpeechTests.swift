import Testing
import ParolaSpeech

@Suite("Speech log tokens")
struct LogSafeSpeechTests {
    @Test("engine kinds log their raw value")
    func engineKinds() {
        let tokens = SpeechEngineKind.allCases.map(\.logToken)
        #expect(tokens == ["apple", "supertonic", "pocket", "qwen"])
    }
}
