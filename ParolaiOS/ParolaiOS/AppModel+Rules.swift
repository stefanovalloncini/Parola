import Foundation
import SwiftUI
import ParolaCore
import ParolaDictation

extension AppModel {
    func loadAutoExportRules() {
        guard let data = defaults.data(forKey: "autoExportRules"),
              let rules = try? JSONDecoder().decode([AutoExportRule].self, from: data) else { return }
        autoExportRules = rules
    }

    func saveAutoExportRules() {
        if let data = try? JSONEncoder().encode(autoExportRules) {
            defaults.set(data, forKey: "autoExportRules")
        }
    }

    func loadIgnoredSegmentRules() {
        guard let data = defaults.data(forKey: "ignoredSegmentRules"),
              let rules = try? JSONDecoder().decode([IgnoredSegmentRule].self, from: data) else {
            ignoredSegmentRules = SuggestedIgnoredPhrases.rules()
            return
        }
        ignoredSegmentRules = rules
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

    func saveIgnoredSegmentRules() {
        if let data = try? JSONEncoder().encode(ignoredSegmentRules) {
            defaults.set(data, forKey: "ignoredSegmentRules")
        }
    }

    static let wordRulesKey = "wordRules"
    static let wordRulesMigratedKey = "didMoveToWordList"

    var transcriptWordRules: [FindReplaceRule] { wordRules.filter(\.appliesTo.includesTranscripts) }

    var dictationWordRules: [FindReplaceRule] { wordRules.filter(\.appliesTo.includesDictation) }

    func loadWordRules() {
        moveToWordListIfNeeded()
        guard let data = defaults.data(forKey: Self.wordRulesKey),
              let rules = try? JSONDecoder().decode([FindReplaceRule].self, from: data) else { return }
        wordRules = rules
    }

    func saveWordRules() {
        if let data = try? JSONEncoder().encode(wordRules) {
            defaults.set(data, forKey: Self.wordRulesKey)
        }
    }

    /// Once: the Find & Replace rules join the word list and apply to both. The old list stays where it was.
    func moveToWordListIfNeeded() {
        guard !defaults.bool(forKey: Self.wordRulesMigratedKey) else { return }
        let moved = WordListMigration.merged(
            wordRules: defaults.data(forKey: Self.wordRulesKey),
            corrections: nil,
            findReplace: defaults.data(forKey: "findReplaceRules"),
            correctionsEnabled: true
        )
        if let data = try? JSONEncoder().encode(moved.rules) {
            defaults.set(data, forKey: Self.wordRulesKey)
        }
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
        guard let data = defaults.data(forKey: "snippets"),
              let stored = try? JSONDecoder().decode([Snippet].self, from: data) else { return }
        snippets = stored
    }

    func saveSnippets() {
        if let data = try? JSONEncoder().encode(snippets) {
            defaults.set(data, forKey: "snippets")
        }
    }

    @discardableResult
    func importSnippets(from data: Data) throws -> Int {
        let imported = try JSONDecoder().decode([Snippet].self, from: data)
        let existing = Set(snippets.map { $0.trigger.lowercased() })
        let fresh = imported.filter { !existing.contains($0.trigger.lowercased()) }
        snippets += fresh
        return fresh.count
    }

    /// Into Exports under the entry's title; a namesake's files are numbered, a re-run replaces its own.
    func runAutoExports(for entry: LibraryEntry) {
        let source = SidecarSource(
            fileExtension: (entry.manifest.originalAudioName as NSString).pathExtension,
            folder: exportsURL,
            baseName: entry.title,
            owner: entry.id
        )
        let jobs = SidecarExportPlanner.plan(
            presets: [], rules: autoExportRules, library: ExportPreset.formatPresets, source: source
        )
        guard !jobs.isEmpty else { return }
        // The add cached what it saved, so this load decodes nothing.
        Task.detached(priority: .utility) { [library] in
            do {
                let loaded = try await library.load(entry.id)
                _ = await ExportRunner.run(jobs, transcript: loaded.document.transcript)
            } catch {
                ParolaLog.error(.export, "auto-export could not start", [.error: .error(error)])
            }
        }
    }
}
