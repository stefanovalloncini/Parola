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

    func loadFindReplaceRules() {
        guard let data = defaults.data(forKey: "findReplaceRules"),
              let rules = try? JSONDecoder().decode([FindReplaceRule].self, from: data) else { return }
        findReplaceRules = rules
    }

    func saveFindReplaceRules() {
        if let data = try? JSONEncoder().encode(findReplaceRules) {
            defaults.set(data, forKey: "findReplaceRules")
        }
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
