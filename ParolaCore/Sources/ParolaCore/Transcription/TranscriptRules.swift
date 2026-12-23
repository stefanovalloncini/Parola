import Foundation

/// The transcript rules a user sets in the app, read from a defaults domain under the app's own
/// settings keys, so a process other than the app can apply the same ignored segments, find and
/// replace rules and hesitation switch the app does.
public enum TranscriptRules {
    public static let ignoredSegmentRulesKey = "ignoredSegmentRules"
    public static let findReplaceRulesKey = "findReplaceRules"
    public static let wordRulesKey = "wordRules"
    public static let removeHesitationsKey = "removeHesitations"

    /// The suggested phrases until the user saves a list of their own, even an empty one.
    public static func ignoredSegmentRules(from defaults: UserDefaults) -> [IgnoredSegmentRule] {
        decoded([IgnoredSegmentRule].self, from: defaults, key: ignoredSegmentRulesKey) ?? SuggestedIgnoredPhrases.rules()
    }

    /// The word list's entries that apply to transcripts, or the Find & Replace list an app that has not moved to the word list yet left.
    public static func findReplaceRules(from defaults: UserDefaults) -> [FindReplaceRule] {
        wordList(from: defaults).filter(\.appliesTo.includesTranscripts)
    }

    /// The whole word list, in the order its entries run, or the Find & Replace list where there is none yet. Reads only: the app
    /// holds the list in memory and writes it whole, so a change made here would be lost.
    public static func wordList(from defaults: UserDefaults) -> [FindReplaceRule] {
        decoded([FindReplaceRule].self, from: defaults, key: wordRulesKey)
            ?? decoded([FindReplaceRule].self, from: defaults, key: findReplaceRulesKey) ?? []
    }

    public static func postProcessor(from defaults: UserDefaults) -> TranscriptPostProcessor {
        TranscriptPostProcessor(
            ignoredRules: ignoredSegmentRules(from: defaults),
            findReplaceRules: findReplaceRules(from: defaults),
            removesHesitations: defaults.bool(forKey: removeHesitationsKey)
        )
    }

    /// The app's defaults domain as the CLI and the MCP server see it; debug builds let `PAROLA_MANAGED_SUITE` name another suite.
    public static func appDomain(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> UserDefaults {
        #if DEBUG
        if let suite = environment["PAROLA_MANAGED_SUITE"].flatMap(UserDefaults.init(suiteName:)) {
            return suite
        }
        #endif
        return UserDefaults(suiteName: "app.parola.ParolaApp") ?? .standard
    }

    private static func decoded<T: Decodable>(_ type: T.Type, from defaults: UserDefaults, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
