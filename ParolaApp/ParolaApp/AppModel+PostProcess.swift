import Foundation
import SwiftUI
import ParolaCore

extension AppModel {

    func loadIgnoredSegmentRules() {
        ignoredSegmentRules = TranscriptRules.ignoredSegmentRules(from: defaults)
    }

    @discardableResult
    func addSuggestedIgnoredPhrases() -> Int {
        let missing = SuggestedIgnoredPhrases.missing(from: ignoredSegmentRules)
        ignoredSegmentRules.append(contentsOf: missing)
        return missing.count
    }

    func offersIgnorePhrase(_ segment: TranscriptSegment) -> Bool {
        IgnoredSegments.offersAsPhrase(segment.text)
    }

    /// Ignore This Phrase…: the add flow, filled with the line's text, waiting for the user to confirm.
    func beginIgnoringPhrase(of segment: TranscriptSegment) {
        guard offersIgnorePhrase(segment) else { return }
        ignoredPhraseDraft = IgnoredPhraseDraft(text: segment.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func confirmIgnoredPhrase() {
        guard let draft = ignoredPhraseDraft else { return }
        ignoredPhraseDraft = nil
        addIgnoredPhrases(fromList: draft.text)
    }

    func cancelIgnoredPhrase() {
        ignoredPhraseDraft = nil
    }

    /// One phrase per line, each added once, a rule that was turned off turned back on; returns how many now apply that did not.
    @discardableResult
    func addIgnoredPhrases(fromList text: String) -> Int {
        let wanted = Set(text.split(whereSeparator: \.isNewline).map { IgnoredSegments.normalized(String($0)) }.filter { !$0.isEmpty })
        var rules = ignoredSegmentRules
        var turnedOn = 0
        for index in rules.indices where !rules[index].enabled && wanted.contains(IgnoredSegments.normalized(rules[index].pattern)) {
            rules[index].enabled = true
            turnedOn += 1
        }
        let phrases = IgnoredSegments.phrases(fromList: text, existing: rules)
        rules.append(contentsOf: phrases.map { IgnoredSegmentRule(pattern: $0) })
        if rules != ignoredSegmentRules { ignoredSegmentRules = rules }
        return turnedOn + phrases.count
    }

    func saveIgnoredSegmentRules() {
        writeJSON(ignoredSegmentRules, for: .ignoredSegmentRules)
    }

    func loadFindReplaceRules() {
        findReplaceRules = TranscriptRules.findReplaceRules(from: defaults)
    }

    func saveFindReplaceRules() {
        writeJSON(findReplaceRules, for: .findReplaceRules)
    }

    var transcriptPostProcessor: TranscriptPostProcessor {
        TranscriptPostProcessor(ignoredRules: ignoredSegmentRules, findReplaceRules: findReplaceRules)
    }

    func postProcess(_ transcript: Transcript) -> Transcript {
        transcriptPostProcessor.apply(transcript)
    }

    /// Completion paths await this so a long regex pass can't hitch the UI as results land. Captions and subtitles fetched from a link say no to hesitations; every other path takes the Transcription Defaults switch.
    func postProcessDetached(_ transcript: Transcript, removingHesitations: Bool = true) async -> Transcript {
        if let postProcessOperation { return await postProcessOperation(transcript) }
        var processor = transcriptPostProcessor
        processor.removesHesitations = removingHesitations && removeHesitations
        return await processor.applyOffActor(transcript)
    }

    /// The Speakers sheet's bulk rename. One simultaneous pass, so a pair like
    /// `["Speaker 1": "Speaker 2", "Speaker 2": "Anna"]` cannot collapse both speakers into Anna:
    /// every segment's new label is read from the label it carried before the pass.
    func applySpeakerRenames(_ renames: [String: String]) {
        var targets: [String: String] = [:]
        for (from, to) in renames where renamesSomething(from, to: to) {
            targets[from.trimmingCharacters(in: .whitespacesAndNewlines)] =
                to.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !targets.isEmpty, let current = transcript else { return }
        var edit = SpeakerAssignmentEdit()
        var reused: [Person] = []
        for (from, to) in targets {
            if let assigned = speakerAssignments[from] {
                edit.assign[to] = assigned
            } else if let existing = person(named: to) {
                edit.assign[to] = existing.id
                reused.append(existing)
            }
            edit.clear.append(from)
        }
        let renamed = current.renamingSpeakers(targets)
        guard renamed != current else { return }
        applyTranscriptEdit(
            renamed,
            actionName: String(localized: "Rename Speaker"),
            assignments: edit.isEmpty ? nil : edit
        )
        guard !reused.isEmpty else { return }
        Task { [peopleStore] in
            // The stored spelling, not the typed one: counting a use must not rename the person.
            for person in reused { _ = await peopleStore.recordUsage(name: person.name) }
            await refreshPeople()
        }
    }
}

struct IgnoredPhraseDraft: Identifiable, Equatable {
    let id = UUID()
    var text: String
}
