import Foundation
import SwiftUI
import ParolaCore

extension AppModel {

    func loadIgnoredSegmentRules() {
        let stored = defaults.storedJSON([IgnoredSegmentRule].self, for: .ignoredSegmentRules)
        if let rules = stored.loaded(ifAbsent: SuggestedIgnoredPhrases.rules()) { ignoredSegmentRules = rules }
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
        defaults.writeJSON(ignoredSegmentRules, for: .ignoredSegmentRules)
    }

    var transcriptPostProcessor: TranscriptPostProcessor {
        TranscriptPostProcessor(ignoredRules: ignoredSegmentRules, findReplaceRules: transcriptWordRules, hits: wordRuleHits)
    }

    func postProcess(_ transcript: Transcript) -> Transcript {
        transcriptPostProcessor.apply(transcript)
    }

    /// Completion paths await this so a long regex pass can't hitch the UI as results land. Captions and subtitles fetched from a link say no to hesitations; every other path takes the Transcription Defaults switch.
    func postProcessDetached(_ transcript: Transcript, removingHesitations: Bool = true) async -> Transcript {
        if let postProcessOperation { return await postProcessOperation(transcript) }
        var processor = transcriptPostProcessor
        processor.removesHesitations = removingHesitations && settings.removeHesitations
        return await processor.applyOffActor(transcript)
    }
}

struct IgnoredPhraseDraft: Identifiable, Equatable {
    let id = UUID()
    var text: String
}
