import Foundation
import Testing
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Transcript text size")
struct TranscriptTextSizeTests {

    @Test("the step clamps to the ramp and step zero is today's size")
    func stepClampsToTheRamp() {
        #expect(TranscriptTextStep(0).points == 17)
        #expect(TranscriptTextStep(0).leading == DS.Spacing.transcriptLeading)
        #expect(TranscriptTextStep(0).scale == 1)
        #expect(TranscriptTextStep(-9).value == -2)
        #expect(TranscriptTextStep(9).value == 3)
        #expect(TranscriptTextStep(-2).canShrink == false)
        #expect(TranscriptTextStep(3).canGrow == false)
        let points = TranscriptTextStep.range.map { TranscriptTextStep($0).points }
        #expect(points == points.sorted())
    }

    @Test("Bigger and Smaller stop at the ends of the ramp and Actual Size returns to zero")
    func modelStopsAtTheEnds() {
        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("text-size"))

        for _ in 0..<10 { model.changeTranscriptTextSize(by: 1) }
        #expect(model.settings.transcriptTextSizeStep == 3)
        #expect(defaults.int(.transcriptTextSizeStep) == 3)

        for _ in 0..<10 { model.changeTranscriptTextSize(by: -1) }
        #expect(model.settings.transcriptTextSizeStep == -2)

        model.resetTranscriptTextSize()
        #expect(model.settings.transcriptTextSizeStep == 0)
        #expect(defaults.int(.transcriptTextSizeStep) == 0)
    }

    @Test("a stored step outside the ramp loads clamped")
    func storedStepLoadsClamped() {
        let defaults = temporaryDefaults()
        defaults.set(40, for: .transcriptTextSizeStep)
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("text-size-stored"))
        #expect(model.settings.transcriptTextSizeStep == 3)
    }

    @Test("Compact Text becomes Small once, and a size chosen since wins")
    func compactTextMigratesToSmall() {
        let migrating = temporaryDefaults()
        migrating.set(true, forKey: "transcriptCompact")
        let model = AppModel(skipBootstrap: true, defaults: migrating, libraryURL: makeTempLibraryURL("text-size-migrating"))
        #expect(model.settings.transcriptTextSizeStep == TranscriptTextSize.small.step)
        #expect(migrating.object(forKey: "transcriptCompact") == nil)

        let chosen = temporaryDefaults()
        chosen.set(true, forKey: "transcriptCompact")
        chosen.set(1, for: .transcriptTextSizeStep)
        let kept = AppModel(skipBootstrap: true, defaults: chosen, libraryURL: makeTempLibraryURL("text-size-chosen"))
        #expect(kept.settings.transcriptTextSizeStep == 1)
    }
}
