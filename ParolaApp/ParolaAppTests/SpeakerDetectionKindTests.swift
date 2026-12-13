import AppKit
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Detect speakers per kind of recording", .serialized)
struct SpeakerDetectionKindTests {

    private func detects(_ model: AppModel) -> [Bool] {
        SpeakerDetectionKind.allCases.map { model.detectsSpeakers(in: $0) }
    }

    @Test("each kind follows Detect speakers until it is changed, then keeps its own choice across a relaunch")
    func kindsFollowUntilChanged() {
        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("speaker-kinds"))
        #expect(detects(model) == [false, false, false])
        model.settings.diarize = true
        #expect(detects(model) == [true, true, true])

        model.setDetectsSpeakers(false, in: .microphone)
        #expect(detects(model) == [true, false, true])
        model.settings.diarize = false
        #expect(detects(model) == [false, false, false])
        model.settings.diarize = true
        #expect(detects(model) == [true, false, true])
        #expect(defaults.string(forKey: "diarizeMicrophone") == "off")
        #expect(defaults.string(forKey: "diarizeFiles") == "")

        let relaunched = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("speaker-kinds-again"))
        #expect(detects(relaunched) == [true, false, true])
    }

    @Test("a run's options detect speakers as its kind of recording says; a link counts as a file")
    func optionsFollowTheKind() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("speaker-kinds-options"))
        model.settings.diarize = true
        model.setDetectsSpeakers(false, in: .systemAudio)
        func diarizes(_ source: EntrySource) -> Bool {
            model.makeOptions(task: .transcribe, model: "stub", language: nil, source: source).diarize
        }
        #expect(diarizes(.file))
        #expect(diarizes(.web))
        #expect(diarizes(.microphone))
        #expect(!diarizes(.systemAudio))
        #expect(!model.currentOptions(for: .systemAudio).diarize)
    }

    @Test("with Detect speakers on, a run on Apple Speech asks for speakers")
    func appleSpeechRunsAskForSpeakers() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("speaker-kinds-apple"))
        model.settings.diarize = true
        let options = model.makeOptions(task: .transcribe, model: "apple-speech-analyzer", language: nil)
        #expect(options.diarize)
    }

    @Test("the Library page's switch shows the files' choice and moves the main switch only while files follow it")
    func librarySwitchIsTheFiles() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("speaker-kinds-library"))
        model.detectsSpeakersInFiles = true
        #expect(model.settings.diarize)
        model.setDetectsSpeakers(false, in: .files)
        #expect(!model.detectsSpeakersInFiles)
        model.detectsSpeakersInFiles = true
        #expect(model.detectsSpeakers(in: .files))
        model.settings.diarize = false
        #expect(model.detectsSpeakersInFiles)
        #expect(IntakeSummary.parts(for: model).contains(String(localized: "Intake.Option.Speakers", defaultValue: "Speakers")))
    }

    @Test("Transcription Defaults has a switch per kind under Detect speakers, showing what each will do")
    func paneListsTheKinds() throws {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("speaker-kinds-pane"))
        model.settings.diarize = true
        model.setDetectsSpeakers(false, in: .microphone)
        let hosted = HostedWindow(TranscriptionDefaultsPane().environment(model), width: 760, height: 1600)
        defer { hosted.close() }
        let elements = HostedAccessibility.elements(in: hosted.host)
        let switches = try SpeakerDetectionKind.allCases.map { kind in
            let match = elements.first { $0.identifier?.hasSuffix("TranscriptionDefaults.Toggle.Diarize.\(kind.rawValue)") == true }
            return try #require(match)
        }
        #expect(switches.map(\.name) == ["Files and links", "Microphone recordings", "App and system audio recordings"])
        #expect(switches.map(isOn) == [true, false, true])
    }

    private func isOn(_ element: HostedAccessibility.Element) -> Bool? {
        let value = element.object.value(forKey: "accessibilityValue")
        if let number = value as? NSNumber { return number.boolValue }
        return (value as? String).map { $0 == "1" }
    }
}
