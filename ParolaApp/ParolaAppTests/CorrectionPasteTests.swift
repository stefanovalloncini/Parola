import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("Paste a list of words")
struct CorrectionPasteTests {
    @Test("the new pairs go in at the end as one undo step, kept on disk; undo takes them all out and redo puts them back")
    func addsAsOneUndoStep() {
        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("corrections-paste"))
        let existing = FindReplaceRule(find: "q three", replace: "Q3", wholeWord: true, appliesTo: .dictation)
        model.ruleLists.wordRules = [existing]
        let undo = UndoManager()
        undo.groupsByEvent = false

        let added = model.ruleLists.addWords(fromList: "Q THREE = Q 3\nkay pee eye → KPI\nsee ess vee\tCSV\nlonely", appliesTo: .transcripts, undoManager: undo)
        #expect(added == 2)
        #expect(model.ruleLists.wordRules.map(\.find) == ["q three", "kay pee eye", "see ess vee"])
        #expect(model.ruleLists.wordRules.map(\.replace) == ["Q3", "KPI", "CSV"])
        #expect(model.ruleLists.wordRules.map(\.appliesTo) == [.dictation, .transcripts, .transcripts])
        let addedAsImported = model.ruleLists.wordRules.dropFirst().allSatisfy { $0.wholeWord && $0.source == .imported }
        #expect(addedAsImported)
        #expect(AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("corrections-paste-2")).ruleLists.wordRules.count == 3)
        #expect(undo.undoActionName == String(localized: "Add Words"))

        undo.undo()
        #expect(model.ruleLists.wordRules == [existing])
        undo.redo()
        #expect(model.ruleLists.wordRules.map(\.find) == ["q three", "kay pee eye", "see ess vee"])

        #expect(model.ruleLists.addWords(fromList: "q three = Q3\n", appliesTo: .both, undoManager: undo) == 0)
        #expect(model.ruleLists.wordRules.count == 3)
    }

    @Test("the sheet says how many pairs go in and, in one line, how many lines it skips and why")
    func summary() {
        let existing = [FindReplaceRule(find: "q three", replace: "Q3")]
        let both = CorrectionList("a → b\nc → d\nq three -> Q3\nlonely", words: existing)
        #expect(WordsPane.pasteSummary(both) == ["2 words to add", "2 lines skipped: 1 with an empty side, 1 already in the list"])
        #expect(WordsPane.pasteSummary(CorrectionList("a → b", words: [])) == ["1 word to add"])
        #expect(WordsPane.pasteSummary(CorrectionList("q three = Q3", words: existing)) == ["0 words to add", "1 line skipped: 1 already in the list"])
    }
}
