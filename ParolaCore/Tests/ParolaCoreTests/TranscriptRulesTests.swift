import Foundation
import Testing
@testable import ParolaCore
import ParolaTestSupport

@Suite("Transcript rules from the app's settings")
struct TranscriptRulesTests {
    @Test("with nothing stored, the suggested phrases are ignored, nothing is replaced and hesitations stay")
    func absentKeysGiveTheAppDefaults() {
        let processor = TranscriptRules.postProcessor(from: temporaryDefaults("transcript-rules-"))

        #expect(processor.ignoredRules.map(\.pattern) == SuggestedIgnoredPhrases.rules().map(\.pattern))
        #expect(processor.findReplaceRules.isEmpty)
        #expect(!processor.removesHesitations)
    }

    @Test("stored rules and the hesitation switch come back as the app wrote them")
    func storedRulesRoundTrip() throws {
        let defaults = temporaryDefaults("transcript-rules-")
        let ignored = [IgnoredSegmentRule(pattern: "Thanks for watching"), IgnoredSegmentRule(pattern: "uh", enabled: false)]
        let replaced = [FindReplaceRule(find: "parola", replace: "Parola", wholeWord: true)]
        defaults.set(try JSONEncoder().encode(ignored), forKey: TranscriptRules.ignoredSegmentRulesKey)
        defaults.set(try JSONEncoder().encode(replaced), forKey: TranscriptRules.findReplaceRulesKey)
        defaults.set(true, forKey: TranscriptRules.removeHesitationsKey)

        let processor = TranscriptRules.postProcessor(from: defaults)

        #expect(processor.ignoredRules == ignored)
        #expect(processor.findReplaceRules == replaced)
        #expect(processor.removesHesitations)
    }

    @Test("an empty ignored list stays empty rather than bringing the suggestions back")
    func emptyIgnoredListIsKept() throws {
        let defaults = temporaryDefaults("transcript-rules-")
        defaults.set(try JSONEncoder().encode([IgnoredSegmentRule]()), forKey: TranscriptRules.ignoredSegmentRulesKey)

        #expect(TranscriptRules.ignoredSegmentRules(from: defaults).isEmpty)
    }

    @Test("data that doesn't decode reads as the defaults")
    func garbageReadsAsDefaults() {
        let defaults = temporaryDefaults("transcript-rules-")
        defaults.set(Data("not json".utf8), forKey: TranscriptRules.ignoredSegmentRulesKey)
        defaults.set(Data("[{\"nope\":1}]".utf8), forKey: TranscriptRules.findReplaceRulesKey)

        let processor = TranscriptRules.postProcessor(from: defaults)

        #expect(processor.ignoredRules.map(\.pattern) == SuggestedIgnoredPhrases.rules().map(\.pattern))
        #expect(processor.findReplaceRules.isEmpty)
    }

    @Test("the app's domain is the managed suite when the environment names one")
    func appDomainHonorsTheSuiteOverride() {
        let suite = temporarySuiteName("transcript-rules-env-")
        UserDefaults(suiteName: suite)?.set(true, forKey: TranscriptRules.removeHesitationsKey)

        let defaults = TranscriptRules.appDomain(environment: ["PAROLA_MANAGED_SUITE": suite])

        #expect(defaults.bool(forKey: TranscriptRules.removeHesitationsKey))
    }
}
