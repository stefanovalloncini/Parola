import Foundation
import SwiftUI
import ParolaCore
import ParolaDictation

extension AppModel {
    func loadAutoExportRules() {
        if let rules = defaults.readJSON([AutoExportRule].self, forKey: "autoExportRules") { autoExportRules = rules }
    }

    func saveAutoExportRules() {
        defaults.writeJSON(autoExportRules, forKey: "autoExportRules")
    }

    func loadIgnoredSegmentRules() {
        let stored = defaults.storedJSON([IgnoredSegmentRule].self, forKey: "ignoredSegmentRules")
        if let rules = stored.loaded(ifAbsent: SuggestedIgnoredPhrases.rules()) { ignoredSegmentRules = rules }
    }

    @discardableResult
    func addSuggestedIgnoredPhrases() -> Int {
        let missing = SuggestedIgnoredPhrases.missing(from: ignoredSegmentRules)
        ignoredSegmentRules.append(contentsOf: missing)
        return missing.count
    }

    /// One phrase per line, each added once; returns how many were new.
    @discardableResult
    func addIgnoredPhrases(fromList text: String) -> Int {
        let phrases = IgnoredSegments.phrases(fromList: text, existing: ignoredSegmentRules)
        guard !phrases.isEmpty else { return 0 }
        ignoredSegmentRules.append(contentsOf: phrases.map { IgnoredSegmentRule(pattern: $0) })
        return phrases.count
    }

    /// Adds the phrase, or switches it back on where the list has it turned off; a pasted list leaves those off.
    func ignorePhrase(_ phrase: String) {
        guard !phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        addIgnoredPhrases(fromList: phrase)
        let ignored = IgnoredSegments.normalized(phrase)
        for index in ignoredSegmentRules.indices where !ignoredSegmentRules[index].enabled {
            if IgnoredSegments.normalized(ignoredSegmentRules[index].pattern) == ignored { ignoredSegmentRules[index].enabled = true }
        }
    }

    func saveIgnoredSegmentRules() {
        defaults.writeJSON(ignoredSegmentRules, forKey: "ignoredSegmentRules")
    }

    static let wordRulesKey = "wordRules"
    static let wordRulesMigratedKey = "didMoveToWordList"

    var transcriptWordRules: [FindReplaceRule] { wordRules.filter(\.appliesTo.includesTranscripts) }

    var dictationWordRules: [FindReplaceRule] { wordRules.filter(\.appliesTo.includesDictation) }

    func loadWordRules() {
        moveToWordListIfNeeded()
        if let rules = defaults.readJSON([FindReplaceRule].self, forKey: Self.wordRulesKey) { wordRules = rules }
    }

    func saveWordRules() {
        defaults.writeJSON(wordRules, forKey: Self.wordRulesKey)
    }

    /// Once: the Find & Replace rules join the word list and apply to both. The old list stays where it was.
    func moveToWordListIfNeeded() {
        guard !defaults.bool(forKey: Self.wordRulesMigratedKey),
              defaults.storedJSON([FindReplaceRule].self, forKey: Self.wordRulesKey) != .unreadable else { return }
        let moved = WordListMigration.merged(
            wordRules: defaults.data(forKey: Self.wordRulesKey),
            corrections: nil,
            findReplace: defaults.data(forKey: "findReplaceRules"),
            correctionsEnabled: true
        )
        defaults.writeJSON(moved.rules, forKey: Self.wordRulesKey)
        defaults.set(true, forKey: Self.wordRulesMigratedKey)
    }

    /// A few seconds after the first hit of a batch, so a run of dictations writes the counts once.
    func scheduleWordRuleHitsSave() {
        guard wordRuleHitsSave == nil else { return }
        wordRuleHitsSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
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

    func loadSnippets() {
        if let stored = defaults.readJSON([Snippet].self, forKey: "snippets") { snippets = stored }
    }

    func saveSnippets() {
        defaults.writeJSON(snippets, forKey: "snippets")
    }

    @discardableResult
    func importSnippets(from data: Data) throws -> Int {
        let imported = try JSONDecoder().decode([Snippet].self, from: data)
        let existing = Set(snippets.map { $0.trigger.lowercased() })
        var ids = Set(snippets.map(\.id))
        let fresh = imported.filter { !existing.contains($0.trigger.lowercased()) }.map { snippet in
            guard !ids.insert(snippet.id).inserted else { return snippet }
            return Snippet(trigger: snippet.trigger, replacement: snippet.replacement, enabled: snippet.enabled)
        }
        snippets += fresh
        return fresh.count
    }

    /// Into Exports under the entry's title; a namesake's files are numbered, a re-run replaces its own.
    func runAutoExports(for entry: LibraryEntry) {
        let source = SidecarSource(
            fileExtension: (entry.manifest.originalAudioName as NSString).pathExtension,
            folder: exportsURL,
            baseName: LibraryEntryDisplay.title(for: entry),
            owner: entry.id
        )
        let jobs = SidecarExportPlanner.plan(
            presets: [], rules: autoExportRules, library: ExportPreset.formatPresets, source: source
        )
        guard !jobs.isEmpty else { return }
        let time = BackgroundTime(named: "Auto-export")
        Task(priority: .utility) {
            defer { time.end() }
            do {
                // The add cached what it saved, so this load decodes nothing.
                let transcript = try await library.load(entry.id).document.transcript
                let results = await ExportRunner.run(jobs, transcript: transcript)
                if let failure = results.compactMap(\.error).first { throw failure }
            } catch {
                ParolaLog.error(.export, "auto-export failed", [.error: .error(error)])
                lastError = FailureText.message(for: error)
            }
        }
    }
}
