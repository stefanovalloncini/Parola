import Foundation
import Testing
@testable import ParolaCore
@testable import ParolaDictation
import ParolaTestSupport

@Suite("Word list")
struct WordListTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let correction = CorrectionRule(from: "q three", to: "Q3")
    private let offCorrection = CorrectionRule(from: "kay pee eye", to: "KPI", enabled: false)
    private let rule = FindReplaceRule(find: "teh", replace: "the", wholeWord: true, created: nil)
    private let regexRule = FindReplaceRule(find: #"\bum\b"#, replace: "", regex: true, created: nil)

    private func data<T: Encodable>(_ value: T) throws -> Data { try JSONEncoder().encode(value) }

    /// The JSON the two lists were saved as before the word list, without the fields it added.
    private let legacyCorrections = Data(#"[{"id":"6F1C2E0A-0000-4000-8000-000000000001","from":"q three","to":"Q3"}]"#.utf8)
    private let legacyRules = Data(#"[{"id":"6F1C2E0A-0000-4000-8000-000000000002","find":"teh","replace":"the","caseSensitive":false,"regex":false,"enabled":true}]"#.utf8)

    @Test("corrections become dictation entries and Find & Replace rules keep applying to both, corrections first, old fields kept")
    func migratesBothLists() throws {
        let moved = WordListMigration.merged(
            wordRules: nil, corrections: try data([correction, offCorrection]), findReplace: try data([rule, regexRule]),
            correctionsEnabled: true, now: now
        )
        #expect(moved.correctionsEnabled)
        #expect(moved.rules.map(\.id) == [correction.id, offCorrection.id, rule.id, regexRule.id])
        #expect(moved.rules.map(\.appliesTo) == [.dictation, .dictation, .both, .both])
        #expect(moved.rules.map(\.enabled) == [true, false, true, true])
        #expect(moved.rules[0].find == "q three" && moved.rules[0].replace == "Q3" && moved.rules[0].wholeWord && !moved.rules[0].regex)
        #expect(moved.rules[3].regex)
        let fresh = moved.rules.allSatisfy { $0.created == now && $0.source == .user && $0.hitCount == 0 && !$0.starred }
        #expect(fresh)
    }

    @Test("the lists as older versions saved them decode and move over")
    func migratesLegacyJSON() {
        let moved = WordListMigration.merged(wordRules: nil, corrections: legacyCorrections, findReplace: legacyRules, correctionsEnabled: true, now: now)
        #expect(moved.rules.map(\.find) == ["q three", "teh"])
        #expect(moved.rules.map(\.appliesTo) == [.dictation, .both])
        #expect(moved.rules[0].caseSensitive == false && moved.rules[0].enabled)
        #expect(moved.rules[1].wholeWord == false)
    }

    @Test("running it again, or over a list already moved, adds nothing")
    func idempotent() throws {
        let corrections = try data([correction])
        let rules = try data([rule])
        let first = WordListMigration.merged(wordRules: nil, corrections: corrections, findReplace: rules, correctionsEnabled: true, now: now)
        let again = WordListMigration.merged(
            wordRules: try data(first.rules), corrections: corrections, findReplace: rules, correctionsEnabled: true, now: now.addingTimeInterval(60)
        )
        #expect(again.rules == first.rules)
    }

    @Test("empty, missing and corrupt lists move over as nothing, and a corrupt one doesn't drop the other")
    func emptyAndCorrupt() throws {
        let corrupt = Data("{not json".utf8)
        #expect(WordListMigration.merged(wordRules: nil, corrections: nil, findReplace: nil, correctionsEnabled: true).rules.isEmpty)
        #expect(WordListMigration.merged(wordRules: nil, corrections: try data([CorrectionRule]()), findReplace: Data("[]".utf8), correctionsEnabled: true).rules.isEmpty)
        let halfCorrupt = WordListMigration.merged(wordRules: corrupt, corrections: corrupt, findReplace: try data([rule]), correctionsEnabled: true, now: now)
        #expect(halfCorrupt.rules.map(\.id) == [rule.id])
        let otherHalf = WordListMigration.merged(wordRules: nil, corrections: try data([correction]), findReplace: Data([0xFF, 0x00]), correctionsEnabled: true, now: now)
        #expect(otherHalf.rules.map(\.id) == [correction.id])
    }

    @Test("with corrections switched off, they come over off while Find & Replace rules keep dictation, and the switch turns on")
    func switchedOffCorrections() throws {
        let withRules = WordListMigration.merged(wordRules: nil, corrections: try data([correction]), findReplace: try data([rule]), correctionsEnabled: false, now: now)
        #expect(withRules.correctionsEnabled)
        #expect(withRules.rules.map(\.enabled) == [false, true])
        let alone = WordListMigration.merged(wordRules: nil, corrections: try data([correction]), findReplace: nil, correctionsEnabled: false, now: now)
        #expect(!alone.correctionsEnabled)
        #expect(alone.rules.map(\.enabled) == [true])
    }

    @Test("dictated text and transcripts read the same after the move as before it")
    func sameOutputBeforeAndAfter() async throws {
        let corrections = [correction, CorrectionRule(from: "macos", to: "macOS", caseSensitive: true)]
        let rules = [rule, regexRule]
        let dictated = "um so q three on macos and MACOS teh end"

        var before = CorrectionRuleSet(rules: corrections).apply(to: dictated)
        before = await FindReplacePostProcessor(rules: rules).process(before)

        let moved = WordListMigration.merged(
            wordRules: nil, corrections: try data(corrections), findReplace: try data(rules), correctionsEnabled: true, now: now
        ).rules
        let after = await FindReplacePostProcessor(rules: moved.filter(\.appliesTo.includesDictation)).process(dictated)
        #expect(after == before)
        #expect(after == "so Q3 on macOS and MACOS the end")

        let segments = [TranscriptSegment(id: 0, start: 0, end: 1, text: "teh q three um plan")]
        let transcriptBefore = GlobalFindReplace.apply(rules: rules, to: segments)
        let transcriptAfter = GlobalFindReplace.apply(rules: moved.filter(\.appliesTo.includesTranscripts), to: segments)
        #expect(transcriptAfter == transcriptBefore)
        #expect(transcriptAfter.map(\.text) == ["the q three plan"])
    }

    @Test("the CLI reads the word list's transcript entries, or the old Find & Replace list until the app has moved")
    func transcriptRulesFromDefaults() throws {
        let defaults = temporaryDefaults("word-list-")
        defaults.set(try data([rule]), forKey: TranscriptRules.findReplaceRulesKey)
        #expect(TranscriptRules.findReplaceRules(from: defaults).map(\.id) == [rule.id])
        let dictationOnly = FindReplaceRule(find: "a", replace: "b", appliesTo: .dictation)
        let transcriptsOnly = FindReplaceRule(find: "c", replace: "d", appliesTo: .transcripts)
        defaults.set(try data([dictationOnly, transcriptsOnly, rule]), forKey: TranscriptRules.wordRulesKey)
        #expect(TranscriptRules.findReplaceRules(from: defaults).map(\.id) == [transcriptsOnly.id, rule.id])
    }

    @Test("each rule that changes text is counted once per change, and the counts land on their entries")
    func countsHits() {
        let hits = WordRuleHits()
        let used = FindReplaceRule(find: "teh", replace: "the", wholeWord: true)
        let unused = FindReplaceRule(find: "zzz", replace: "y")
        let set = FindReplaceRuleSet(rules: [used, unused], hits: hits)
        _ = set.apply(to: "teh cat")
        _ = set.apply(to: "teh dog")
        _ = set.apply(to: "a bird")
        let tallies = hits.drain()
        #expect(tallies[used.id]?.count == 2)
        #expect(tallies[unused.id] == nil)
        #expect(hits.drain().isEmpty)
        let counted = [used, unused].addingHits(tallies)
        #expect(counted.map(\.hitCount) == [2, 0])
        #expect(counted[0].lastHit != nil && counted[1].lastHit == nil)
    }

    @Test("the speech prompt sends starred entries first, then the most used, dictation entries only until a shared one is used or starred")
    func promptOrder() {
        let rules = [
            FindReplaceRule(find: "a", replace: "Alpha", appliesTo: .dictation),
            FindReplaceRule(find: "b", replace: "Bravo", appliesTo: .dictation, hitCount: 3),
            FindReplaceRule(find: "c", replace: "Charlie", appliesTo: .both),
            FindReplaceRule(find: "d", replace: "Delta", appliesTo: .both, hitCount: 1),
            FindReplaceRule(find: "e", replace: "Echo", appliesTo: .transcripts, starred: true),
            FindReplaceRule(find: "f", replace: "Foxtrot", appliesTo: .dictation, starred: true),
            FindReplaceRule(find: "g+", replace: "Golf", regex: true, appliesTo: .dictation, starred: true),
            FindReplaceRule(find: "h", replace: "Hotel", enabled: false, appliesTo: .dictation),
        ]
        #expect(FindReplaceRule.vocabularyPrompt(vocabulary: "Marco", rules: rules, words: ["Zulu"]) == "Marco, Foxtrot, Bravo, Delta, Alpha, Zulu")
        #expect(FindReplaceRule.vocabularyPrompt(vocabulary: "Marco", rules: rules, limit: 22) == "Marco, Foxtrot, Bravo")
    }
}
