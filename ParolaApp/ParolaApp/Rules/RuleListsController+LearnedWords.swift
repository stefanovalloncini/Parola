import AppKit
import Foundation
import ParolaCore
import ParolaDictation

extension RuleListsController {
    /// Watches the field a typed take went into, so a word the user fixes there joins the word list. A translated take's words are not the ones heard.
    func watchForFix(after report: DictationTakeReport) {
        guard settings.learnsFromFixes, report.outcome == .inserted, report.edit == nil, report.translatesInto == nil, !report.finalText.isEmpty,
              let target = report.target, !target.isSecure, target.processID != ProcessInfo.processInfo.processIdentifier,
              let makeField = fixWatchField else { return }
        stopFixWatch()
        let field = makeField(target.processID)
        let inserted = report.finalText
        let language = report.details.language ?? settings.selectedLanguage
        fixWatch = Task { [weak self] in
            let pair = await FixWatch(clock: ContinuousClock()).run(inserted: inserted, field: field)
            guard let self, !Task.isCancelled else { return }
            fixWatch = nil
            if let pair { considerFix(pair, language: language) }
        }
    }

    func stopFixWatch() {
        fixWatch?.cancel()
        fixWatch = nil
    }

    /// Checked on the main actor, where the spell checker lives, once for the single pair the watch settled on.
    @discardableResult
    func considerFix(_ pair: LearnedPair, language: String?) -> FindReplaceRule? {
        let knows = spellingKnows
        guard FixLearning.isWorthLearning(pair, isKnownWord: { knows($0, language) }) else { return nil }
        return learnFix(pair)
    }

    /// Only when the notice can show, so every learned word is announced with its Undo.
    @discardableResult
    func learnFix(_ pair: LearnedPair) -> FindReplaceRule? {
        guard settings.learnsFromFixes, canAnnounceLearnedWord(),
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

enum SpellingCheck {
    /// True when the system spell checker accepts `word` in `language`, or in the user's languages when nil.
    @MainActor
    static func knows(_ word: String, language: String?) -> Bool {
        let checker = NSSpellChecker.shared
        let usable = language.flatMap { code in checker.availableLanguages.first { $0 == code || $0.hasPrefix(code + "_") } }
        let miss = checker.checkSpelling(of: word, startingAt: 0, language: usable, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
        return miss.location == NSNotFound
    }
}
