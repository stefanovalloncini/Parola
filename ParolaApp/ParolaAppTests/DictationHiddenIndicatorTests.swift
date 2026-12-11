import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("Hidden dictation indicator", .serialized)
struct DictationHiddenIndicatorTests {
    private func hiddenController() throws -> DictationController {
        let controller = DictationController()
        controller.speak = { _, _ in }
        controller.indicatorStyle = try #require(DictationIndicatorStyle(rawValue: "hidden"))
        return controller
    }

    private func take(_ controller: DictationController, ending outcome: DictationOutcome, cleanupFailure: DictationCleanupFailure? = nil) {
        let generation = controller.coordinatorGeneration
        controller.handleStateChange(.listening, generation: generation)
        controller.handleStateChange(.transcribing, generation: generation)
        controller.takeFinished(DictationTakeReport(
            endedAt: Date(), duration: 2, target: nil, rawText: "hi", finalText: "hi", outcome: outcome,
            details: DictationTakeDetails(), cleanupFailure: cleanupFailure
        ))
        controller.handleStateChange(.idle, generation: generation)
    }

    @Test("nothing is up while listening and transcribing, nor for a take that went in")
    func nothingWhileDictating() throws {
        let controller = try hiddenController()
        let generation = controller.coordinatorGeneration
        controller.handleStateChange(.listening, generation: generation)
        #expect(!controller.hudIsUp)
        controller.handleStateChange(.transcribing, generation: generation)
        #expect(!controller.hudIsUp)
        take(controller, ending: .inserted)
        #expect(!controller.hudIsUp)
    }

    @Test("a failure, a take that heard nothing and text that went in without its clean-up still show")
    func failuresStillShow() throws {
        let controller = try hiddenController()
        let generation = controller.coordinatorGeneration
        controller.handleStateChange(.listening, generation: generation)
        controller.handleStateChange(.failed("Microphone busy"), generation: generation)
        #expect(controller.hudIsUp)
        controller.dismissFailure()
        #expect(!controller.hudIsUp)

        take(controller, ending: .empty)
        #expect(controller.beat == .nothingHeard)
        #expect(controller.hudIsUp)

        take(controller, ending: .inserted, cleanupFailure: .timedOut)
        #expect(controller.hudIsUp)

        controller.handleStateChange(.listening, generation: controller.coordinatorGeneration)
        #expect(!controller.hudIsUp, "the next take hides the last one's note")
    }

    @Test("Hidden is a choice that says errors still appear, a launch keeps it, a backup carries it and an unknown value is the default")
    func storedLikeTheOthers() throws {
        let hidden = try #require(DictationIndicatorStyle(rawValue: "hidden"))
        #expect(DictationIndicatorStyle.allCases.last == hidden)
        #expect(hidden.description.contains("Errors still appear"))

        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("hidden-indicator"))
        model.settings.dictationIndicatorStyleRaw = hidden.rawValue
        #expect(model.dictationController.indicatorStyle == hidden)
        #expect(AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("hidden-indicator-2")).settings.dictationIndicatorStyle == hidden)
        #expect(SettingsExportService.exportPayload(defaults: defaults)["dictationIndicatorStyleRaw"] as? String == "hidden")

        defaults.set("sparkles", forKey: "dictationIndicatorStyleRaw")
        #expect(AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("hidden-indicator-3")).settings.dictationIndicatorStyle == .nearField)
    }
}
