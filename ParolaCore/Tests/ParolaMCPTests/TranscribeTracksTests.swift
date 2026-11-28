import Foundation
import Testing
import ParolaCore
@testable import ParolaMCP

@Suite("parola_transcribe tracks")
struct TranscribeTracksTests {
    private func refusal(_ args: [String: Any]) -> String? {
        do {
            _ = try TranscribeRequest(args: args)
            return nil
        } catch let error as MCPToolError {
            return error.message
        } catch {
            return "\(error)"
        }
    }

    @Test("tracks name their speakers, a speaker left out is the file's name, and a null path beside them counts as none")
    func tracksParse() throws {
        let request = try TranscribeRequest(args: [
            "path": NSNull(),
            "tracks": [["path": "/tmp/show/anna.wav", "speaker": "Anna"], ["path": "/tmp/show/marco.wav"]],
        ])

        #expect(request.tracks?.map(\.speaker) == ["Anna", "marco"])
        #expect(request.tracks?.map(\.url.path) == ["/tmp/show/anna.wav", "/tmp/show/marco.wav"])
    }

    @Test("tracks are refused beside a path, with an empty speaker, with the same file twice, or alone")
    func tracksRefusals() {
        let two: [[String: Any]] = [["path": "/tmp/show/anna.wav"], ["path": "/tmp/show/marco.wav"]]
        #expect(refusal(["path": "/tmp/a.wav", "tracks": two]) == "Pass either path or tracks, not both.")
        #expect(refusal(["tracks": [["path": "/tmp/show/anna.wav", "speaker": " "], ["path": "/tmp/show/marco.wav"]]])?
            .contains("speaker") == true)
        #expect(refusal(["tracks": [["path": "/tmp/show/anna.wav"], ["path": "/tmp/show/../show/anna.wav", "speaker": "B"]]])?
            .contains("same file") == true)
        #expect(refusal(["tracks": [["path": "/tmp/show/anna.wav"]]])?.contains("at least 2") == true)
    }
}
