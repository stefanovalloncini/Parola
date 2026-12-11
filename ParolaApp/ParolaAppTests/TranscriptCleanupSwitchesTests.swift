import AppKit
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Transcript clean-up switches", .serialized)
struct TranscriptCleanupSwitchesTests {
    private func makeModel(_ label: String, defaults: UserDefaults = temporaryDefaults()) -> AppModel {
        AppModel(bootstrap: AppBootstrap(
            mode: .test, library: makeTempLibraryURL(label), defaultsOverride: defaults,
            sideEffects: [], filePicker: TestFilePicker(), clock: ContinuousClock()
        ))
    }

    private func switchNames(in pane: some View, model: AppModel) -> [String] {
        let hosted = HostedWindow(pane.environment(model), width: 760, height: 2000)
        defer { hosted.close() }
        return HostedAccessibility.elements(in: hosted.host)
            .filter { $0.role == NSAccessibility.Role.checkBox.rawValue }
            .compactMap(\.name)
    }

    @Test("sentence joining and the repeat filter start on, as runs had them, and each switch reaches the run's options")
    func joiningAndRepeatFilterReachTheOptions() {
        let defaults = temporaryDefaults()
        let model = makeModel("cleanup-switches", defaults: defaults)
        #expect(model.currentOptions.mergesSentences)
        #expect(model.currentOptions.filtersHallucinations)

        model.settings.joinsSentences = false
        model.settings.removesRepeatedLines = false
        let options = model.currentOptions
        #expect(!options.mergesSentences)
        #expect(!options.filtersHallucinations)

        let reopened = makeModel("cleanup-switches-reopened", defaults: defaults)
        #expect(!reopened.settings.joinsSentences)
        #expect(!reopened.settings.removesRepeatedLines)
    }

    @Test("leading dashes stay unless the switch is on, and the switch reaches the run's options")
    func leadingDashesReachTheOptions() {
        let model = makeModel("cleanup-dashes")
        #expect(!model.currentOptions.removesLeadingDashes)
        model.settings.removesLeadingDashes = true
        #expect(model.currentOptions.removesLeadingDashes)
    }

    @Test("segments keep their length until a maximum is picked, and the pick reaches the run's options")
    func maximumLengthReachesTheOptions() throws {
        let model = makeModel("cleanup-length")
        #expect(model.currentOptions.maximumSegmentLength == nil)
        model.settings.maximumSegmentLength = 80
        #expect(model.currentOptions.maximumSegmentLength == 80)

        let hosted = HostedWindow(TranscriptionDefaultsPane().environment(model), width: 760, height: 2000)
        defer { hosted.close() }
        let found = HostedAccessibility.elements(in: hosted.host).first {
            $0.identifier?.hasSuffix("TranscriptionDefaults.Picker.MaximumSegmentLength") == true
        }
        let picker = try #require(found)
        #expect(picker.role == NSAccessibility.Role.popUpButton.rawValue)
        #expect(picker.name == "Maximum segment length")
        #expect(picker.value == "80 characters")
    }

    @Test("Transcription Defaults lists the clean-up switches together, hesitations first")
    func paneListsTheSwitches() {
        let model = makeModel("cleanup-switches-pane")
        let names = switchNames(in: TranscriptionDefaultsPane(), model: model)
        let start = names.firstIndex(of: "Remove hesitations")
        #expect(start != nil, "\(names)")
        guard let start else { return }
        #expect(
            Array(names[start...].prefix(4)) == ["Remove hesitations", "Join sentences", "Remove repeated lines", "Remove leading dashes"],
            "\(names)"
        )
    }
}
