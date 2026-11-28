import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Bridge getTranscript")
struct GetTranscriptShapeTests {

    private func reply(for transcript: Transcript?) async throws -> [String: AutomationValue]? {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("get-transcript"))
        model.transcript = transcript
        let server = try ParolaAutomationServer(model: model)
        let response = await server.dispatch(id: "t", cmd: "getTranscript", args: AutomationArgs())
        withExtendedLifetime(server) {}
        guard case .object(let fields)? = response.result else { return nil }
        return fields
    }

    @Test("text is Transcript.text, and speakerText comes only with a speaker")
    func textAndSpeakerText() async throws {
        let plain = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: " Hello there. "),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "General Kenobi."),
            ],
            language: "en",
            modelName: "tiny"
        )
        let unlabelled = try #require(try await reply(for: plain))
        #expect(unlabelled["text"] == .string("Hello there. General Kenobi."))
        #expect(unlabelled["speakerText"] == nil)

        var spoken = plain
        spoken.segments[0].speaker = "Ann"
        spoken.segments[1].speaker = "Bob"
        let labelled = try #require(try await reply(for: spoken))
        #expect(labelled["text"] == .string("Hello there. General Kenobi."))
        #expect(labelled["speakerText"] == .string("Ann: Hello there.\nBob: General Kenobi."))

        #expect(try await reply(for: nil) == nil)
    }
}
