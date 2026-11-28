import Foundation
import Testing
import ParolaTestSupport
@testable import ParolaCore
@testable import parola

@Suite("transcribe --tracks")
struct ConversationTracksFlagTests {
    @Test("two files with --tracks come back as one transcript, each line under its file's speaker and each said once")
    func twoTracksMakeOneConversation() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-cli-tracks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let voice = TestAudio.sine(seconds: 2, hz: 220, amplitude: 0.3)
        let quiet = [Float](repeating: 0, count: voice.count)
        let alice = try TestAudio.write(channels: [voice + quiet], to: folder.appendingPathComponent("alice.wav"))
        let bob = try TestAudio.write(channels: [quiet + voice], to: folder.appendingPathComponent("bob.wav"))
        let mocks = MockTranscriberRegistry()
        await mocks.install(engineID: nil, response: MockTranscriberResponse(
            segments: [
                TranscriptSegmentSeed(start: 0.2, end: 1.8, text: "Hi Bob, welcome to the show."),
                TranscriptSegmentSeed(start: 2.2, end: 3.8, text: "Thanks for having me."),
            ],
            durationSeconds: 4
        ))
        let session = TranscriptionSession(
            modelStore: ModelStore(modelsDirectory: folder.appendingPathComponent("models")),
            registry: EngineRegistry(mocks: mocks),
            idleTimeout: 5
        )
        let command = try Transcribe.parse([
            alice.path, bob.path, "--tracks", "--track-name", "Alice", "--track-name", "Bob", "-m", "openai_whisper-tiny",
        ])

        let transcript = try await command.conversation(session: session, mixdown: nil)

        #expect(transcript.segments.map(\.speaker) == ["Alice", "Bob"])
        #expect(transcript.segments.map(\.text) == ["Hi Bob, welcome to the show.", "Thanks for having me."])
    }

    @Test("without names each file speaks under its own name; a name for only some files, a repeated name, or speaker detection is refused before anything runs")
    func namesAndRefusals() throws {
        let command = try Transcribe.parse(["/tmp/Anna.wav", "/tmp/Marco.m4a", "--tracks"])
        let tracks = try command.conversationTracks([URL(fileURLWithPath: "/tmp/Anna.wav"), URL(fileURLWithPath: "/tmp/Marco.m4a")])
        #expect(tracks.map(\.speaker) == ["Anna", "Marco"])

        #expect(throws: (any Error).self) { try Transcribe.parse(["a.wav", "b.wav", "--tracks", "--track-name", "Anna"]) }
        #expect(throws: (any Error).self) { try Transcribe.parse(["a.wav", "b.wav", "--tracks", "--track-name", "Anna", "--track-name", "anna"]) }
        #expect(throws: (any Error).self) { try Transcribe.parse(["a.wav", "b.wav", "--tracks", "--diarize"]) }
        #expect(throws: (any Error).self) { try Transcribe.parse(["a.wav", "b.wav", "--track-name", "Anna", "--track-name", "Marco"]) }
    }
}
