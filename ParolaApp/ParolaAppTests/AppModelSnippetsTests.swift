import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("AppModel snippets")
struct AppModelSnippetsTests {

    private func makeModel(_ defaults: UserDefaults? = nil) -> AppModel {
        AppModel(skipBootstrap: true, defaults: defaults ?? temporaryDefaults(), libraryURL: makeTempLibraryURL("snippets"))
    }

    @Test("setting snippets persists them under the snippets key")
    func snippetsPersistOnSet() {
        let model = makeModel()
        model.ruleLists.snippets = [
            Snippet(trigger: "brb", replacement: "be right back"),
            Snippet(trigger: "omw", replacement: "on my way"),
        ]

        let stored = model.defaults.readJSON([Snippet].self, forKey: RuleListsController.snippetsDefaultsKey)
        #expect(stored?.map(\.trigger) == ["brb", "omw"])
    }

    @Test("a fresh model reloads the snippets a prior model saved")
    func snippetsRoundTrip() {
        let defaults = temporaryDefaults()
        let first = makeModel(defaults)
        first.ruleLists.snippets = [Snippet(trigger: "sig", replacement: "Best,\nStefano")]

        let reloaded = makeModel(defaults)

        #expect(reloaded.ruleLists.snippets.count == 1)
        #expect(reloaded.ruleLists.snippets.first?.trigger == "sig")
        #expect(reloaded.ruleLists.snippets.first?.replacement == "Best,\nStefano")
    }

    @Test("makeSnippetExpander expands an enabled, immediate trigger")
    func expanderExpandsImmediate() async {
        let model = makeModel()
        model.ruleLists.snippets = [Snippet(trigger: "ty", replacement: "thank you")]

        let expander = model.ruleLists.makeSnippetExpander()
        let output = await expander.process("ty for the help")

        #expect(output == "thank you for the help")
    }

    @Test("makeSnippetExpander skips disabled snippets")
    func expanderSkipsDisabled() async {
        let model = makeModel()
        model.ruleLists.snippets = [Snippet(trigger: "ty", replacement: "thank you", enabled: false)]

        let output = await model.ruleLists.makeSnippetExpander().process("ty")

        #expect(output == "ty")
    }

    @Test("the first launch moves corrections and Find & Replace rules into the word list once, and leaves both old lists in place")
    func movesToWordListOnce() throws {
        let defaults = temporaryDefaults()
        let corrections = [CorrectionRule(from: "macos", to: "macOS", caseSensitive: true)]
        let rules = [FindReplaceRule(find: "teh", replace: "the", wholeWord: true, created: nil)]
        let correctionData = try JSONEncoder().encode(corrections)
        let ruleData = try JSONEncoder().encode(rules)
        defaults.set(correctionData, forKey: SettingKey.correctionRules.rawValue)
        defaults.set(ruleData, forKey: SettingKey.findReplaceRules.rawValue)

        let first = makeModel(defaults)
        #expect(first.ruleLists.wordRules.map(\.find) == ["macos", "teh"])
        #expect(first.ruleLists.wordRules.map(\.appliesTo) == [.dictation, .both])
        #expect(first.ruleLists.wordRules.first?.caseSensitive == true)
        #expect(defaults.data(forKey: SettingKey.correctionRules.rawValue) == correctionData)
        #expect(defaults.data(forKey: SettingKey.findReplaceRules.rawValue) == ruleData)

        first.ruleLists.wordRules.removeFirst()
        let second = makeModel(defaults)
        #expect(second.ruleLists.wordRules.map(\.find) == ["teh"], "a removed correction came back from the old list")
    }

    @Test("a backup from before the word list brings its rules in, next to the entries already there")
    func olderBackupJoinsTheList() throws {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        model.ruleLists.wordRules = [FindReplaceRule(find: "kept", replace: "Kept")]
        let old = [CorrectionRule(from: "q three", to: "Q3")]
        SettingsExportService.apply(["correctionRules": ["__type": "data", "value": try JSONEncoder().encode(old).base64EncodedString()]], defaults: defaults)
        model.reloadSettings()
        #expect(model.ruleLists.wordRules.map(\.find) == ["kept", "q three"])
    }
}
