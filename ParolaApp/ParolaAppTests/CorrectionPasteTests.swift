import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("Paste a list of corrections")
struct CorrectionPasteTests {
    @Test("the new pairs go in at the end as one undo step, kept on disk; undo takes them all out and redo puts them back")
    func addsAsOneUndoStep() {
        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("corrections-paste"))
        let existing = CorrectionRule(from: "q three", to: "Q3")
        model.correctionRules = [existing]
        let undo = UndoManager()
        undo.groupsByEvent = false

        let added = model.addCorrections(fromList: "Q THREE = Q 3\nkay pee eye → KPI\nsee ess vee\tCSV\nlonely", undoManager: undo)
        #expect(added == 2)
        #expect(model.correctionRules.map(\.from) == ["q three", "kay pee eye", "see ess vee"])
        #expect(model.correctionRules.map(\.to) == ["Q3", "KPI", "CSV"])
        #expect(AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("corrections-paste-2")).correctionRules.count == 3)
        #expect(undo.undoActionName == String(localized: "Add Corrections"))

        undo.undo()
        #expect(model.correctionRules == [existing])
        undo.redo()
        #expect(model.correctionRules.map(\.from) == ["q three", "kay pee eye", "see ess vee"])

        #expect(model.addCorrections(fromList: "q three = Q3\n", undoManager: undo) == 0)
        #expect(model.correctionRules.count == 3)
    }

    @Test("the sheet says how many pairs go in and, in one line, how many lines it skips and why")
    func summary() {
        let existing = [CorrectionRule(from: "q three", to: "Q3")]
        let both = CorrectionList("a → b\nc → d\nq three -> Q3\nlonely", existing: existing)
        #expect(CorrectionsPane.pasteSummary(both) == ["2 corrections to add", "2 lines skipped: 1 with an empty side, 1 already in the list"])
        #expect(CorrectionsPane.pasteSummary(CorrectionList("a → b", existing: [])) == ["1 correction to add"])
        #expect(CorrectionsPane.pasteSummary(CorrectionList("q three = Q3", existing: existing)) == ["0 corrections to add", "1 line skipped: 1 already in the list"])
    }
}
