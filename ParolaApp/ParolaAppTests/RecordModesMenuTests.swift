import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Record menu rows")
struct RecordModesMenuTests {
    private func makeModel(features: Set<ParolaFeature>? = nil) -> AppModel {
        AppModel(bootstrap: AppBootstrap(
            mode: .test, library: makeTempLibraryURL("record-modes"), defaultsOverride: temporaryDefaults(),
            sideEffects: [], filePicker: TestFilePicker(), clock: ContinuousClock(),
            enabledFeaturesOverride: features
        ))
    }

    @Test("a detected meeting leads, then the microphone with its input and system audio, then captions and dictation")
    func order() {
        let model = makeModel()
        model.detectedMeetingAppName = "Zoom"
        let rows = RecordModesMenu.rows(for: model, input: "Studio Mic")
        #expect(rows.map { $0?.mode } == [.meeting(app: "Zoom"), .microphone, .systemAudio, nil, .liveCaptions, .dictation])
        #expect(rows[1]?.subtitle == "Studio Mic")
        #expect(rows[2]?.subtitle == String(localized: "All apps"))
    }

    @Test("with no call in progress the menu starts at the microphone, and a turned-off source has no row")
    func noMeeting() {
        let all = RecordModesMenu.rows(for: makeModel(), input: nil)
        #expect(all.first??.mode == .microphone)
        let micAndDictation = RecordModesMenu.rows(for: makeModel(features: [.micRecording, .dictation]), input: nil)
        #expect(micAndDictation.map { $0?.mode } == [.microphone, nil, .dictation])
    }
}
