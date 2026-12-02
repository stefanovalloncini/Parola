import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Picking an entry's audio track", .serialized)
struct EntryAudioTrackTests {
    private func silentWAV() throws -> URL {
        let frames = 4_800
        var data = Data()
        func ascii(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func le32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func le16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        ascii("RIFF"); le32(UInt32(36 + frames * 2)); ascii("WAVE")
        ascii("fmt "); le32(16); le16(1); le16(1); le32(16_000); le32(32_000); le16(2); le16(16)
        ascii("data"); le32(UInt32(frames * 2))
        data.append(Data(count: frames * 2))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-track-pick-\(UUID().uuidString).wav")
        try data.write(to: url)
        return url
    }

    @Test("a track reads as its number, with the language the file names for it")
    func labels() throws {
        let english = try #require(LanguageDisplay.name(for: "en"))
        #expect(AppModel.audioTrackLabel(AudioTrackInfo(id: 7, number: 2, languageCode: "en")) == "Track 2 · \(english)")
        #expect(AppModel.audioTrackLabel(AudioTrackInfo(id: 7, number: 2, languageCode: nil)) == "Track 2")
    }

    @Test("picking a track asks to transcribe again with it, the track already read asks nothing, and other asks keep the pick")
    func asks() async throws {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("track-pick"))
        let wav = try silentWAV()
        defer { try? FileManager.default.removeItem(at: wav) }
        var transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 0.3, text: "hello")], language: "en", modelName: "openai_whisper-tiny"
        )
        transcript.audioTrack = 5
        let entry = try await model.library.add(transcript: transcript, audioSource: wav, category: .transcription, title: "Dubbed film")
        model.refreshLibrary()
        _ = await waitUntil(timeoutMs: 10_000) { model.libraryEntry(id: entry.id) != nil }
        model.loadEntry(entry.id)
        let loaded = await waitUntil(timeoutMs: 10_000) { model.selectedEntryID == entry.id && model.transcript != nil }
        #expect(loaded)

        #expect(model.audioTrackValue(among: [AudioTrackInfo(id: 5, number: 2, languageCode: nil)]) == "Track 2")
        #expect(model.audioTrackValue(among: []) == "Auto")

        model.askToTranscribeAgain(audioTrack: 5, label: "Track 2")
        #expect(model.pendingRetranscribe == nil)

        model.askToTranscribeAgain(audioTrack: 9, label: "Track 3")
        #expect(model.pendingRetranscribe?.audioTrack == 9)
        #expect(model.pendingRetranscribe?.choiceLabel == "Track 3")

        model.pendingRetranscribe = nil
        model.askToTranscribeAgain(audioTrack: nil, label: "Auto")
        #expect(model.pendingRetranscribe != nil)
        #expect(model.pendingRetranscribe?.audioTrack == nil)

        model.pendingRetranscribe = nil
        model.askToTranscribeAgain()
        #expect(model.pendingRetranscribe?.audioTrack == 5)

        #expect(await model.audioTracksOfOpenEntry().isEmpty)
    }
}
