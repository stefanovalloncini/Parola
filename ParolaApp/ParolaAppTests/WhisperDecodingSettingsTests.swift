import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Whisper decoding settings")
struct WhisperDecodingSettingsTests {
    private func makeModel(_ defaults: UserDefaults, _ name: String) -> AppModel {
        AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL(name))
    }

    private func decoding(_ model: AppModel, source: EntrySource = .file) -> WhisperDecoding {
        model.makeOptions(task: .transcribe, model: "stub", language: nil, source: source).whisperDecoding
    }

    @Test("a run's options start at the standard decode, take the pane's choices, and keep them across a relaunch")
    func choicesReachTheOptions() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults, "whisper-decoding")
        #expect(decoding(model) == .standard)

        model.settings.whisperChunksAtPauses = false
        #expect(!decoding(model).chunksAtPauses)
        #expect(!decoding(model, source: .microphone).chunksAtPauses)

        model.settings.whisperTemperature = 0.4
        model.settings.whisperSamplingCandidates = 2
        #expect(decoding(model) == WhisperDecoding(chunksAtPauses: false, temperature: 0.4, samplingCandidates: 2))

        let relaunched = makeModel(defaults, "whisper-decoding-again")
        #expect(decoding(relaunched) == WhisperDecoding(chunksAtPauses: false, temperature: 0.4, samplingCandidates: 2))
    }
}
