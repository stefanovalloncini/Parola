import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("Scratchpad Save to History")
struct ScratchpadSaveToHistoryTests {
    private func makeModel() -> AppModel {
        AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("scratchpad-history"))
    }

    @Test("what the Scratchpad holds becomes a History row named Scratchpad, the text left in place")
    func savesARow() throws {
        let model = makeModel()
        let scratchpad = ScratchpadController(autosaveName: nil)
        scratchpad.model = model
        scratchpad.text = "  Call Anna about the budget.\n"

        scratchpad.saveToHistory()

        let record = try #require(model.dictationHistory.records.first)
        #expect(model.dictationHistory.records.count == 1)
        #expect(record.finalText == "Call Anna about the budget.")
        #expect(record.rawText == record.finalText)
        #expect(record.appName == String(localized: "Scratchpad"))
        #expect(record.bundleID == nil)
        #expect(record.outcome == .inserted)
        #expect(scratchpad.text == "  Call Anna about the budget.\n")
        #expect(scratchpad.justSaved)
    }

    @Test("nothing is saved from an empty Scratchpad or while History is off")
    func savesNothing() {
        let model = makeModel()
        #expect(model.saveScratchpadToHistory(" \n ") == nil)
        model.settings.dictationHistoryEnabled = false
        #expect(!model.canSaveScratchpadToHistory)
        #expect(model.saveScratchpadToHistory("Notes") == nil)
        #expect(model.dictationHistory.records.isEmpty)
    }
}
