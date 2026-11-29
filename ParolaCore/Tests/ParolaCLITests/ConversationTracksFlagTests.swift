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

    @Test("without names each file speaks under its own name; a name for only some files, a repeated name, or speaker detection is refused before anything runs")
    func namesAndRefusals() throws {
        let command = try Transcribe.parse(["/tmp/Anna.wav", "/tmp/Marco.m4a", "--tracks"])
        let tracks = try command.conversationTracks([URL(fileURLWithPath: "/tmp/Anna.wav"), URL(fileURLWithPath: "/tmp/Marco.m4a")])
        #expect(tracks.map(\.speaker) == ["Anna", "Marco"])

        let refusals: [([String], String)] = [
            (["a.wav", "b.wav", "--tracks", "--track-name", "Anna"], "give one name per file"),
            (["a.wav", "b.wav", "--tracks", "--track-name", "Anna", "--track-name", "anna"], "both named anna"),
            (["a.wav", "./a.wav", "--tracks"], "same file"),
            (["a.wav", "b.wav", "--tracks", "--diarize"], "can't be combined with --diarize"),
            (["a.wav", "b.wav", "--track-name", "Anna", "--track-name", "Marco"], "--track-name names the files of --tracks"),
        ]
        for (arguments, reason) in refusals {
            #expect(Self.refusal(arguments)?.contains(reason) == true, "\(arguments) was not refused for \(reason)")
        }
    }
}

@Suite("transcribe --tracks --save")
struct ConversationTracksSaveTests {
    @Test("--save writes a bundle titled after the tracks' folder, its audio the mix, its manifest naming the speakers, and the scratch folder goes, with one a killed run left")
    func saveWritesTheBundle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("parola-cli-save-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("Episode 12")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let voice = TestAudio.sine(seconds: 2, hz: 220, amplitude: 0.3)
        let quiet = [Float](repeating: 0, count: voice.count)
        let alice = try TestAudio.write(channels: [voice + quiet], to: folder.appendingPathComponent("alice.wav"))
        let bob = try TestAudio.write(channels: [quiet + voice], to: folder.appendingPathComponent("bob.wav"))
        let mocks = MockTranscriberRegistry()
        await mocks.install(engineID: nil, response: MockTranscriberResponse(
            segments: [TranscriptSegmentSeed(start: 0.2, end: 1.8, text: "Hi Bob, welcome to the show.")], durationSeconds: 4
        ))
        let session = TranscriptionSession(
            modelStore: ModelStore(modelsDirectory: root.appendingPathComponent("models")),
            registry: EngineRegistry(mocks: mocks),
            idleTimeout: 5
        )
        let output = root.appendingPathComponent("out.json")
        let bundle = root.appendingPathComponent("chat.parola")
        let scratch = root.appendingPathComponent(ConversationScratch.commandLinePrefix + UUID().uuidString)
        let killed = root.appendingPathComponent(ConversationScratch.commandLinePrefix + UUID().uuidString)
        let running = root.appendingPathComponent(ConversationScratch.commandLinePrefix + UUID().uuidString)
        for folder in [killed, running] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: killed.path)
        let command = try Transcribe.parse([
            alice.path, bob.path, "--tracks", "--track-name", "Alice", "--track-name", "Bob", "-m", "openai_whisper-tiny",
            "-f", "json", "-o", output.path, "--save", bundle.path,
        ])

        try await command.transcribeConversation(session: session, scratch: scratch)

        let document = try ParolaDocument.read(at: bundle)
        #expect(document.manifest.title == "Episode 12")
        #expect(document.manifest.conversationSpeakers == ["Alice", "Bob"])
        #expect(document.transcript.segments.map(\.speaker) == ["Alice"])
        let audio = try #require(document.audioURL)
        #expect(abs(try TestAudio.read(audio).seconds - 4) < 0.01)
        #expect(FileManager.default.fileExists(atPath: output.path))
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
        #expect(!FileManager.default.fileExists(atPath: killed.path))
        #expect(FileManager.default.fileExists(atPath: running.path))
    }
}
