import Testing
import WhisperKit
@testable import ParolaCore

@Suite("Whisper's marker for silence")
struct BlankMarkerTests {
    @Test("silence is never handed on as [BLANK_AUDIO], alone or behind words, so a dictation can't type it")
    func neverWritten() async {
        func text(_ raw: String) -> String {
            WhisperSegmentMapping.segment(TranscriptionSegment(start: 0, end: 2, text: raw), id: 0).text
        }
        #expect(text(" [BLANK_AUDIO]") == "")
        #expect(text(" See you at seven. [BLANK_AUDIO]") == "See you at seven.")
        #expect(text(" Blank audio is silence.") == "Blank audio is silence.")

        let (stream, continuation) = AsyncStream.makeStream(of: StreamingEvent.self)
        let sink = EventSink(continuation: continuation)
        sink.handlePartial(text: "[BLANK_AUDIO]")
        sink.handlePartial(text: "See you [BLANK_AUDIO] at seven")
        continuation.finish()
        var partials: [String] = []
        for await event in stream { if case .partial(let text) = event { partials.append(text) } }
        #expect(partials == ["See you at seven"])
    }
}
