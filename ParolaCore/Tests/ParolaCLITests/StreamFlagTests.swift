import Foundation
import os
import Testing
import ParolaTestSupport
@testable import ParolaCore
@testable import parola

@Suite("transcribe --stream")
struct StreamFlagTests {
    private static let clear = "\r\u{1B}[2K"

    /// The message a parse is refused with, only when the command's own checks refuse it.
    private static func refusal(_ arguments: [String]) -> String? {
        do {
            _ = try Transcribe.parse(arguments)
            return nil
        } catch {
            let message = Transcribe.message(for: error)
            return message.contains("Unknown option") || message.contains("Unexpected argument") ? nil : message
        }
    }

    @Test("the text shows on one line of stderr as the file is decoded, and the line is cleared before the transcript is written")
    func showsTheTextAsItIsDecoded() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-cli-stream-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try TestAudio.write(channels: [TestAudio.sine(seconds: 1, hz: 220, amplitude: 0.3)], to: folder.appendingPathComponent("clip.wav"))
        let mocks = MockTranscriberRegistry()
        await mocks.install(engineID: nil, response: MockTranscriberResponse(
            segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "Hello there, Anna.")],
            partials: ["Hello", "Hello there,", "Hello there, Anna."]
        ))
        let session = TranscriptionSession(
            modelStore: ModelStore(modelsDirectory: folder.appendingPathComponent("models")),
            registry: EngineRegistry(mocks: mocks),
            idleTimeout: 5
        )
        let written = OSAllocatedUnfairLock<[String]>(initialState: [])
        let live = LiveText(width: 40) { line in written.withLock { $0.append(line) } }
        let command = try Transcribe.parse([clip.path, "--stream", "-m", "openai_whisper-tiny"])
        #expect(command.stream)

        let transcript = try await command.decode(
            FileAudioSource(url: clip), options: TranscriptionOptions(model: "openai_whisper-tiny"), session: session,
            emitter: MCPProgressEmitter(enabled: false), live: live
        )

        #expect(transcript.segments.map(\.text) == ["Hello there, Anna."])
        let lines = written.withLock { $0 }
        #expect(lines == [
            Self.clear + "… Hello", Self.clear + "… Hello there,", Self.clear + "… Hello there, Anna.", Self.clear,
        ])
    }

    @Test("a long text keeps its last whole words within the line")
    func fitsTheLine() {
        let text = "one two three four five six seven eight nine ten"
        let fitted = LiveText.fitted(text, width: 20)
        #expect(fitted == "eight nine ten")
        #expect(LiveText.fitted("short\nlines  here", width: 40) == "short lines here")
    }

    @Test("--stream is refused beside --mcp, --tracks or several files")
    func refusals() {
        #expect(Self.refusal(["clip.wav", "--stream", "--mcp"])?.contains("--mcp") == true)
        #expect(Self.refusal(["a.wav", "b.wav", "--stream", "--tracks"])?.contains("--tracks") == true)
        #expect(Self.refusal(["a.wav", "b.wav", "--stream", "--output-dir", "out"])?.contains("one file") == true)
    }
}
