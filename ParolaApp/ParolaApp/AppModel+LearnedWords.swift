import Foundation
import ParolaCore
import ParolaDictation

extension AppModel {
    /// Watches the field a typed take went into, so a word the user fixes there joins the word list.
    func watchForFix(after report: DictationTakeReport) {
        guard learnsFromFixes, report.outcome == .inserted, report.edit == nil, !report.finalText.isEmpty,
              let target = report.target, !target.isSecure, target.processID != ProcessInfo.processInfo.processIdentifier,
              let makeField = fixWatchField else { return }
        stopFixWatch()
        let field = makeField(target.processID)
        let inserted = report.finalText
        fixWatch = Task { [weak self] in
            let pair = await FixWatch(clock: ContinuousClock()).run(inserted: inserted, field: field)
            guard let self, !Task.isCancelled else { return }
            fixWatch = nil
            if let pair { learnFix(pair) }
        }
    }

    func stopFixWatch() {
        fixWatch?.cancel()
        fixWatch = nil
    }

    /// Only when the notice can show, so every learned word is announced with its Undo.
    @discardableResult
    func learnFix(_ pair: LearnedPair) -> FindReplaceRule? {
        guard learnsFromFixes, canAnnounceLearnedWord(),
              let entry = FixLearning.entry(for: pair, in: wordRules, rejected: rejectedLearnedWords) else { return nil }
        wordRules.append(entry)
        dictationController.noteLearned(pair, entry: entry.id)
        return entry
    }

    /// The notice's Undo: the entry goes, and its pair is never learned again.
    func undoLearnedWord(_ id: FindReplaceRule.ID) {
        guard let entry = wordRules.first(where: { $0.id == id }) else { return }
        wordRules.removeAll { $0.id == id }
        let key = LearnedPair(heard: entry.find, written: entry.replace).key
        defaults.set(Array(rejectedLearnedWords.union([key])).sorted(), for: .learnedWordsRejected)
    }

    var rejectedLearnedWords: Set<String> {
        Set(defaults.stringArray(forKey: SettingKey.learnedWordsRejected.rawValue) ?? [])
    }
}
