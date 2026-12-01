import AppKit
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Speaker model in Details", .serialized)
struct SpeakerModelRowTests {

    private func transcript(speakerModel: String?) -> Transcript {
        var transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "hello", speaker: "Speaker 1"),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "there", speaker: "Speaker 2"),
            ],
            language: "en",
            modelName: "stub"
        )
        transcript.speakerModelName = speakerModel
        return transcript
    }

    private func detailsWords(_ model: AppModel) -> [String] {
        let hosted = HostedWindow(
            TranscriptDetails(facts: TranscriptFacts()).environment(model),
            width: MainWindowLayout.inspectorWidth, height: 700
        )
        defer { hosted.close() }
        return HostedAccessibility.words(in: hosted.host)
    }

    @Test("Details names the model that found the speakers, and leaves the row out when none did")
    func detailsNamesTheSpeakerModel() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("speaker-model-row"))
        model.transcript = transcript(speakerModel: ModelStore.speakerKitModelName)
        let labelled = detailsWords(model)
        #expect(labelled.contains("Speaker model"), "\(labelled)")
        #expect(labelled.contains("Pyannote 3"), "\(labelled)")

        model.transcript = transcript(speakerModel: nil)
        let unlabelled = detailsWords(model)
        #expect(!unlabelled.contains("Speaker model"), "\(unlabelled)")
    }
}
