import Foundation
import ParolaCore
import ParolaDictation

extension RuleListsController {
    static let wordRulesMigratedKey = "didMoveToWordList"

    /// The entries file and meeting transcripts run, in list order.
    var transcriptWordRules: [FindReplaceRule] { wordRules.filter(\.appliesTo.includesTranscripts) }

    /// The entries dictation runs, in list order; none while the dictation switch is off.
    var dictationWordRules: [FindReplaceRule] {
        settings.dictationCorrectionsEnabled ? wordRules.filter(\.appliesTo.includesDictation) : []
    }

    func loadWordRules() {
        moveToWordListIfNeeded()
        if let stored = defaults.storedJSON([FindReplaceRule].self, for: .wordRules).loaded(ifAbsent: []) { wordRules = stored }
    }

    func saveWordRules() {
        defaults.writeJSON(wordRules, for: .wordRules)
    }

    /// Once per settings domain: the corrections and the Find & Replace rules join the word list. Both old lists stay where they were, so the version before this one still reads them.
    func moveToWordListIfNeeded() {
        guard !defaults.bool(forKey: Self.wordRulesMigratedKey),
              defaults.storedJSON([FindReplaceRule].self, for: .wordRules) != .unreadable else { return }
        let moved = WordListMigration.merged(
            wordRules: defaults.data(forKey: SettingKey.wordRules.rawValue),
            corrections: defaults.data(forKey: SettingKey.correctionRules.rawValue),
            findReplace: defaults.data(forKey: SettingKey.findReplaceRules.rawValue),
            correctionsEnabled: defaults.bool(.dictationCorrectionsEnabled)
        )
        defaults.writeJSON(moved.rules, for: .wordRules)
        if moved.correctionsEnabled != defaults.bool(.dictationCorrectionsEnabled) {
            defaults.set(moved.correctionsEnabled, for: .dictationCorrectionsEnabled)
            settings.dictationCorrectionsEnabled = moved.correctionsEnabled
        }
        defaults.set(true, forKey: Self.wordRulesMigratedKey)
    }

    /// Word-list entries run top to bottom, so their order is the user's to set.
    func moveWordRules(fromOffsets source: IndexSet, toOffset destination: Int) {
        wordRules.move(fromOffsets: source, toOffset: destination)
    }

    /// The new pairs of a pasted list go in at the end as one undo step, matching whole words; returns how many.
    @discardableResult
    func addWords(fromList text: String, appliesTo: FindReplaceRule.AppliesTo, undoManager: UndoManager?) -> Int {
        let added = CorrectionList(text, words: wordRules).pairs.map {
            FindReplaceRule(find: $0.from, replace: $0.to, wholeWord: true, appliesTo: appliesTo, source: .imported)
        }
        addRules(added, to: \.wordRules, undoManager: undoManager, actionName: String(localized: "Add Words"))
        return added.count
    }

    /// A pair another program sent, at the end of the list as a pasted one is.
    func addWord(heard: String, written: String, appliesTo: FindReplaceRule.AppliesTo) -> FindReplaceRule {
        let rule = FindReplaceRule(find: heard, replace: written, wholeWord: true, appliesTo: appliesTo, source: .imported)
        wordRules.append(rule)
        return rule
    }

    /// The entry it took out, or nil when the list has none with that id.
    func removeWord(_ id: FindReplaceRule.ID) -> FindReplaceRule? {
        wordRules.firstIndex { $0.id == id }.map { wordRules.remove(at: $0) }
    }

    /// A few seconds after the first hit of a batch, so a burst of takes or a long transcript writes the counts once.
    func scheduleWordRuleHitsSave() {
        guard wordRuleHitsSave == nil else { return }
        let clock = self.clock
        wordRuleHitsSave = Task { [weak self] in
            try? await clock.sleep(for: .seconds(5))
            self?.saveWordRuleHits()
        }
    }

    func saveWordRuleHits() {
        wordRuleHitsSave?.cancel()
        wordRuleHitsSave = nil
        let tallies = wordRuleHits.drain()
        guard !tallies.isEmpty else { return }
        wordRules = wordRules.addingHits(tallies)
    }
}

extension CorrectionList {
    /// A pasted list checked against the word list's find text.
    init(_ text: String, words: [FindReplaceRule]) {
        self.init(text, existing: words.map { CorrectionRule(id: $0.id, from: $0.find, to: $0.replace) })
    }
}
