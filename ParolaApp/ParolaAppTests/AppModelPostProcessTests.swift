import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("AppModel post-process")
struct AppModelPostProcessTests {

    private func makeModel(_ defaults: UserDefaults? = nil) -> AppModel {
        AppModel(skipBootstrap: true, defaults: defaults ?? temporaryDefaults(), libraryURL: makeTempLibraryURL("postprocess"))
    }

    private static func transcript(_ texts: [String]) -> Transcript {
        let segments = texts.enumerated().map { idx, text in
            TranscriptSegment(id: idx, start: Double(idx), end: Double(idx) + 1, text: text)
        }
        return Transcript(segments: segments, language: "en", modelName: "tiny")
    }

    @Test("the settings keys are the ones core reads the rules from, so a rename breaks here and not in another process")
    func settingKeysMatchCoreRuleKeys() {
        #expect(SettingKey.ignoredSegmentRules.rawValue == TranscriptRules.ignoredSegmentRulesKey)
        #expect(SettingKey.findReplaceRules.rawValue == TranscriptRules.findReplaceRulesKey)
        #expect(SettingKey.wordRules.rawValue == TranscriptRules.wordRulesKey)
        #expect(SettingKey.snippets.rawValue == Snippet.defaultsKey)
        #expect(SettingKey.removeHesitations.rawValue == TranscriptRules.removeHesitationsKey)
    }

    @Test("rules the app saved read back the same through core's reader")
    func savedRulesReadBackThroughCore() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        model.ruleLists.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "Thanks for watching")]
        model.ruleLists.saveIgnoredSegmentRules()
        model.ruleLists.wordRules = [
            FindReplaceRule(find: "parola", replace: "Parola"),
            FindReplaceRule(find: "q three", replace: "Q3", appliesTo: .dictation),
        ]
        model.settings.removeHesitations = true

        let processor = TranscriptRules.postProcessor(from: defaults)

        #expect(processor.ignoredRules == model.ruleLists.ignoredSegmentRules)
        #expect(processor.findReplaceRules == model.ruleLists.transcriptWordRules)
        #expect(processor.findReplaceRules.map(\.find) == ["parola"])
        #expect(processor.removesHesitations)
        let reloaded = makeModel(defaults)
        #expect(reloaded.ruleLists.ignoredSegmentRules == model.ruleLists.ignoredSegmentRules)
        #expect(reloaded.ruleLists.wordRules == model.ruleLists.wordRules)
    }

    @Test("postProcess drops segments that exactly match an ignored pattern")
    func dropsIgnoredSegments() {
        let model = makeModel()
        model.ruleLists.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "uh")]

        let out = model.ruleLists.postProcess(Self.transcript(["Uh", "real content", " uh "]))

        #expect(out.segments.map(\.text) == ["real content"])
    }

    @Test("postProcess keeps a disabled ignore rule from filtering")
    func disabledIgnoreRuleNoOp() {
        let model = makeModel()
        model.ruleLists.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "uh", enabled: false)]

        let out = model.ruleLists.postProcess(Self.transcript(["uh", "content"]))

        #expect(out.segments.count == 2)
    }

    @Test("postProcess applies find/replace to surviving segments")
    func appliesFindReplace() {
        let model = makeModel()
        model.ruleLists.wordRules = [FindReplaceRule(find: "color", replace: "colour")]

        let out = model.ruleLists.postProcess(Self.transcript(["the color is bright", "no match here"]))

        #expect(out.segments[0].text == "the colour is bright")
        #expect(out.segments[1].text == "no match here")
    }

    @Test("postProcess filters first, then rewrites the remaining text")
    func filtersThenRewrites() {
        let model = makeModel()
        model.ruleLists.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "noise")]
        model.ruleLists.wordRules = [FindReplaceRule(find: "teh", replace: "the")]

        let out = model.ruleLists.postProcess(Self.transcript(["noise", "teh end"]))

        #expect(out.segments.map(\.text) == ["the end"])
    }

    @Test("postProcess leaves the transcript untouched when no rules are set")
    func noRulesIsIdentity() {
        let model = makeModel()
        model.ruleLists.ignoredSegmentRules = []
        model.ruleLists.wordRules = []
        let input = Self.transcript(["one", "two", "three"])

        let out = model.ruleLists.postProcess(input)

        #expect(out.segments == input.segments)
        #expect(out.language == input.language)
        #expect(out.modelName == input.modelName)
    }

    @Test("case-sensitive find/replace only matches the exact casing")
    func caseSensitiveFindReplace() {
        let model = makeModel()
        model.ruleLists.wordRules = [FindReplaceRule(find: "ios", replace: "iOS", caseSensitive: true)]

        let out = model.ruleLists.postProcess(Self.transcript(["ios and IOS"]))

        #expect(out.segments[0].text == "iOS and IOS")
    }

    @Test("a fresh model reloads the ignored-segment rules a prior model saved")
    func ignoredRulesRoundTrip() {
        let defaults = temporaryDefaults()
        let first = makeModel(defaults)
        first.ruleLists.ignoredSegmentRules = [
            IgnoredSegmentRule(pattern: "um"),
            IgnoredSegmentRule(pattern: "[music]", enabled: false),
        ]

        let reloaded = makeModel(defaults)

        #expect(reloaded.ruleLists.ignoredSegmentRules.map(\.pattern) == ["um", "[music]"])
        #expect(reloaded.ruleLists.ignoredSegmentRules.last?.enabled == false)
    }

    @Test("a fresh model reloads the find/replace rules a prior model saved")
    func findReplaceRulesRoundTrip() {
        let defaults = temporaryDefaults()
        let first = makeModel(defaults)
        first.ruleLists.wordRules = [
            FindReplaceRule(find: "gmt", replace: "GMT"),
            FindReplaceRule(find: #"\d+"#, replace: "N", regex: true),
        ]

        let reloaded = makeModel(defaults)

        #expect(reloaded.ruleLists.wordRules.map(\.find) == ["gmt", #"\d+"#])
        #expect(reloaded.ruleLists.wordRules.last?.regex == true)
    }

    @Test("reloading restores the suggested ignore rules once the defaults key is gone")
    func ignoredRulesResetWhenKeyAbsent() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        model.ruleLists.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "secret")]

        defaults.removeObject(forKey: "ignoredSegmentRules")
        model.ruleLists.loadIgnoredSegmentRules()

        #expect(model.ruleLists.ignoredSegmentRules.map(\.pattern) == SuggestedIgnoredPhrases.defaults)
    }

    @Test("reloading clears the in-memory word list once the defaults key is gone")
    func findReplaceRulesResetWhenKeyAbsent() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        model.ruleLists.wordRules = [FindReplaceRule(find: "color", replace: "colour")]

        defaults.removeObject(forKey: "wordRules")
        model.ruleLists.loadWordRules()

        #expect(model.ruleLists.wordRules.isEmpty)
    }

    @Test("user rules run before the Italian orthography pass")
    func rulesRunBeforeOrthography() async {
        let model = makeModel()
        model.ruleLists.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "noise")]
        model.ruleLists.wordRules = [FindReplaceRule(find: "perchè", replace: "per quale motivo")]
        var input = Self.transcript(["noise", "perchè no", "un pò"])
        input.language = "it"

        let synchronous = model.ruleLists.postProcess(input)
        let detached = await model.postProcessDetached(input)

        #expect(synchronous.segments.map(\.text) == ["per quale motivo no", "un po'"])
        #expect(detached.segments == synchronous.segments)
    }
}

@MainActor
@Suite("Stage live text and the ignore rules")
struct StageLiveTextRulesTests {

    private func makeModel() -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("livetidy"))
        model.ruleLists.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "see you at the stand"), IgnoredSegmentRule(pattern: "[Music]")]
        model.beginLiveText()
        return model
    }

    @Test("a built-in phrase and a user rule never reach the live segments, and the saved take drops the same lines")
    func droppedLinesStayOffTheStage() async {
        let model = makeModel()
        let raw = ["[Music]", "Hello there", "See you at the stand!", "Subtitles by the Amara.org community", "Second line"]
        for (index, text) in raw.enumerated() {
            await model.handleStreamingEvent(.confirmed(TranscriptSegment(id: index, start: Double(index), end: Double(index) + 1, text: text)))
        }
        #expect(model.liveSegments.map(\.text) == ["Hello there", "Second line"])

        let finished = TranscriptCleanup.apply(to: Transcript(
            segments: raw.enumerated().map { TranscriptSegment(id: $0, start: 0, end: 1, text: $1) }, language: "en", modelName: ""
        ))
        #expect(model.ruleLists.postProcess(finished).segments.map(\.text) == model.liveSegments.map(\.text))
    }

    @Test("a partial the rules would drop whole is hidden, and a normal one shows")
    func wholeLinePartialIsHidden() async {
        let model = makeModel()
        await model.handleStreamingEvent(.partial(text: "[Music]"))
        #expect(model.livePartialText.isEmpty)
        await model.handleStreamingEvent(.partial(text: "See you at the stand"))
        #expect(model.livePartialText.isEmpty)
        await model.handleStreamingEvent(.partial(text: "see you at the"))
        #expect(model.livePartialText == "see you at the")
    }
}
