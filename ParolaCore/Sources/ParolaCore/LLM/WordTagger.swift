import Foundation
import NaturalLanguage

/// What the system knows of the words in a meeting's notes. A call can block for a minute while macOS fetches the language's data,
/// so it is only asked through ``WordLookup``.
struct WordTagger: Sendable {
    /// Whether the text opens with a person's name.
    let isPerson: @Sendable (_ text: String) -> Bool
    /// The nouns of a note in their base form, without the names of people.
    let nouns: @Sendable (_ note: String) -> Set<String>

    /// The system's own; nil when this device lacks any of the language's data. That check only looks and never fetches.
    static func system(for language: String) -> WordTagger? {
        let language = NLLanguage(language)
        let schemes: [NLTagScheme] = [.lexicalClass, .lemma, .nameType]
        guard Set(schemes).isSubset(of: NLTagger.availableTagSchemes(for: .word, language: language)) else { return nil }
        @Sendable func tagger(of text: String) -> NLTagger {
            let tagger = NLTagger(tagSchemes: schemes)
            tagger.string = text
            tagger.setLanguage(language, range: text.startIndex..<text.endIndex)
            return tagger
        }
        return WordTagger(
            isPerson: { tagger(of: $0).tag(at: $0.startIndex, unit: .word, scheme: .nameType).0 == .personalName },
            nouns: { note in
                let tagger = tagger(of: note)
                var nouns: Set<String> = []
                tagger.enumerateTags(
                    in: note.startIndex..<note.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace, .omitPunctuation]
                ) { tag, range in
                    guard tag == .noun, tagger.tag(at: range.lowerBound, unit: .word, scheme: .nameType).0 != .personalName else { return true }
                    nouns.insert(tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue ?? String(note[range]))
                    return true
                }
                return nouns
            }
        )
    }
}

/// One summary's lookups. They run off the Swift pool and take no longer than `limit` together: past it, or without the
/// language's data, the rest of the summary goes on without them.
actor WordLookup {
    static let limit = Duration.seconds(2)

    private let language: String?
    private let makeTagger: @Sendable (String) -> WordTagger?
    private var tagger: WordTagger?
    private var left: Duration

    init(language: String?, limit: Duration = WordLookup.limit, makeTagger: @escaping @Sendable (String) -> WordTagger?) {
        self.language = language
        self.makeTagger = makeTagger
        left = limit
    }

    /// What `read` makes of the tagger; nil when there is none to ask.
    func reading<Reading: Sendable>(_ read: @escaping @Sendable (WordTagger) -> Reading) async -> Reading? {
        guard let language, left > .zero else { return nil }
        let started = ContinuousClock.now
        let found = await AsyncTimeout.run(left) { [tagger, makeTagger] in
            await offActorIO { (tagger ?? makeTagger(language)).map { (tagger: $0, reading: read($0)) } }
        }
        guard let found, let found else {
            left = .zero
            return nil
        }
        tagger = found.tagger
        left -= started.duration(to: .now)
        return found.reading
    }
}
