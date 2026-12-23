import Foundation

/// Finds the personal data in what is about to leave Parola, on this device alone: e-mail and street addresses, phone and card
/// numbers, IBANs, tax and identity numbers, and people's names. Names and street addresses can be missed, so whatever shows the
/// result says so.
public struct PersonalDataFinder: Sendable {
    /// How long the system may take over the names of one text. Past it the names Parola knows are still found.
    static let lookupLimit = Duration.seconds(8)

    private let rules: PersonalDataRules
    private let people: [String]
    private let makeTagger: @Sendable (_ language: String) -> WordTagger?
    private let limit: Duration

    /// `people` are the names the app knows from elsewhere, such as the people directory; a transcript's own speakers are always looked for.
    public init(rules: PersonalDataRules, people: [String] = []) {
        self.init(rules: rules, people: people, makeTagger: WordTagger.system)
    }

    init(
        rules: PersonalDataRules, people: [String] = [], limit: Duration = PersonalDataFinder.lookupLimit,
        makeTagger: @escaping @Sendable (_ language: String) -> WordTagger?
    ) {
        self.rules = rules
        self.people = people
        self.limit = limit
        self.makeTagger = makeTagger
    }

    /// Everything found in `content`, and what makes the hidden copy of it. After `earlier`, as from one row of a file to the next or from one
    /// question of a chat to the next, a person keeps the number they had there and what was found there is hidden here too.
    @concurrent
    public func search(_ content: PersonalDataContent, after earlier: PersonalDataMask? = nil) async -> PersonalDataSearch {
        let fields = Self.fields(of: content)
        let chains = fields.map { PersonalDataChain($0.texts, isName: $0.isName, isTyped: $0.isTyped, isPrompt: $0.isPrompt) }
        var names = earlier?.names ?? PersonalDataNames()
        var looksUpNames = true
        if rules.kinds.contains(.name) {
            for speaker in Self.speakers(in: content) { names.add(speaker, from: .speaker) }
            for person in people { names.add(person, from: .directory) }
            var heard: [HeardName] = []
            for (field, chain) in zip(fields, chains) where !field.isName {
                heard += PersonalDataWriting.introducedNames(in: chain.text).map { HeardName(name: chain.text.substring($0)) }
                if chain.ignoresCase { heard += PersonalDataWriting.introducedNamesWithoutCapitals(in: chain.text).map { HeardName(name: $0) } }
                heard += Self.turnNames(in: chain.text)
            }
            let (tagged, unanswered) = await taggedNames(in: fields, chains: chains)
            looksUpNames = unanswered.isEmpty
            heard += tagged
            for name in heard.sorted(by: { $0.name.utf16.count > $1.name.utf16.count }) { names.add(name.name, from: .heard) }
            for (index, (field, chain)) in zip(fields, chains).enumerated() where !field.isSpeaker {
                let isGerman = Self.language(of: field, chain) == "de"
                let nouns = isGerman ? PersonalDataFirstNames.germanNouns(in: chain.words) : []
                let found = Set(PersonalDataFirstNames.people(in: chain.text, words: chain.words, ignoresCase: field.isName))
                for name in found.sorted(by: { ($1.utf16.count, $0) < ($0.utf16.count, $1) }) {
                    // German writes every noun with a capital, so the word after a first name may be no surname.
                    let after = isGerman ? PersonalDataNames.words(of: PersonalDataText(name)).dropFirst().map(\.folded).filter(nouns.contains) : []
                    names.add(name, from: .heard, tied: Set(after))
                }
                guard unanswered.contains(index), !isGerman, !field.isName, !chain.ignoresCase else { continue }
                names.addCapitalized(in: chain.text, words: chain.words)
            }
            let starts = heard.filter(\.opensSentence).flatMap { PersonalDataNames.words(of: PersonalDataText($0.name)).prefix(1).map(\.folded) }
            names.settle(with: chains.filter { !$0.isName }, namedAtStart: Set(starts))
        }
        var mask = PersonalDataMask(rules: rules, names: names, after: earlier)
        for (field, chain) in zip(fields, chains) { mask.learn(from: chain, isTranscript: field.isTranscript) }
        if rules.kinds.contains(.address) { mask.learn(addresses: await detectedAddresses(in: chains)) }
        return PersonalDataSearch(mask: mask, fields: fields, chains: chains, looksUpNames: looksUpNames)
    }

    // MARK: - Names

    /// A name read in the text, and whether a sentence opened with it.
    private struct HeardName {
        let name: String
        var opensSentence = false
    }

    /// The names the system tags in each field, asked in the field's own language, and the fields it couldn't answer for.
    private func taggedNames(in fields: [Field], chains: [PersonalDataChain]) async -> (names: [HeardName], unanswered: Set<Int>) {
        var names: [HeardName] = []
        var unanswered: Set<Int> = []
        var lookups: [String: WordLookup] = [:]
        for (index, (field, chain)) in zip(fields, chains).enumerated() where !field.isSpeaker && chain.words.count > 1 {
            // Pieces that follow one another with a space read as the sentence they are.
            let text = chain.text.string.replacingOccurrences(of: "\n", with: " ")
            guard let language = Self.language(of: field, chain) else { continue }
            let lookup = lookups[language] ?? WordLookup(language: language, limit: limit, makeTagger: makeTagger)
            lookups[language] = lookup
            guard let ranges = await lookup.reading({ $0.people(text) }) else {
                unanswered.insert(index)
                continue
            }
            for range in ranges where range.upperBound <= chain.text.length {
                let name = chain.text.substring(range)
                guard name.contains(where: \.isUppercase) || !name.contains(where: \.isLowercase) else { continue }
                let opens = chain.words.first { $0.range.lowerBound >= range.lowerBound }?.opensSentence == true
                names.append(HeardName(name: name, opensSentence: opens))
            }
        }
        return (names, unanswered)
    }

    /// The two-letter code of the language a field is in, guessed from its text where nothing says it.
    private static func language(of field: Field, _ chain: PersonalDataChain) -> String? {
        let known = field.language?.prefix { $0.isLetter }.lowercased()
        return known.flatMap { $0.count == 2 ? $0 : nil } ?? TextLanguageGuess.dominantLanguage(of: chain.text.string)
    }

    /// The street addresses the system's own detector sees, which knows more countries than Parola's patterns. It reads what is on this
    /// device, and still gets no longer than a lookup does.
    private func detectedAddresses(in chains: [PersonalDataChain]) async -> [String] {
        let texts = chains.filter { !$0.isName }.map { $0.text.string.replacingOccurrences(of: "\n", with: " ") }
        return await AsyncTimeout.run(limit) {
            await offActorIO { () -> [String] in
                guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue) else { return [] }
                return texts.flatMap { text in
                    detector.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).map { (text as NSString).substring(with: $0.range) }
                }.filter { (address: String) in address.contains { $0.isNumber } && address.contains { $0.isLetter } }
            }
        } ?? []
    }

    private static func speakers(in content: PersonalDataContent) -> [String] {
        let transcript = content.transcript
        let inWords = transcript.segments.flatMap { $0.words ?? [] }.compactMap(\.speaker)
        let owners = (transcript.actionItems ?? []).compactMap(\.assignee)
        var seen = Set<String>()
        return (transcript.uniqueSpeakers + inWords + owners).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static let turn = PersonalDataPattern(#"(?:^|\n)(?:\[[^\]\n]{1,20}\]\s*)?((?-i:\p{Lu})[\p{L}'’.\-]*(?:\s\p{L}[\p{L}'’.\-]*){0,3}):[ \t]+\S"#)

    /// Who speaks in a text laid out as turns, "Laura: …" more than once, as an AI prompt lays out a transcript. The headings a prompt asks for
    /// are in capitals or on a line of their own.
    private static func turnNames(in text: PersonalDataText) -> [HeardName] {
        var counts: [String: Int] = [:]
        for range in turn.ranges(in: text, group: 1) {
            let name = text.substring(range)
            if name.contains(where: \.isLowercase) { counts[name, default: 0] += 1 }
        }
        return counts.filter { $0.value > 1 }.map { HeardName(name: $0.key) }
    }

    // MARK: - Fields

    /// One part of the content. The pieces of a transcript's lines are read as one text, since a number can run over two of them.
    struct Field: Sendable {
        var texts: [String]
        var places: [PersonalDataPlace]
        var language: String?
        /// A title or a file name, where a name is often in lower case and no sentence tells it from a word.
        var isName = false
        /// A note someone typed, where a name is often in lower case too.
        var isTyped = false
        var isPrompt = false

        var isSpeaker: Bool { places == [.speaker] }
        var isTranscript: Bool { if case .line = places.first { true } else { false } }
    }

    static func fields(of content: PersonalDataContent) -> [Field] {
        let transcript = content.transcript
        let segments = transcript.segments
        var fields: [Field] = []
        func add(_ texts: [String], _ place: PersonalDataPlace, language: String? = nil, isName: Bool = false, isTyped: Bool = false) {
            for text in texts where !text.isEmpty {
                fields.append(Field(texts: [text], places: [place], language: language, isName: isName, isTyped: isTyped))
            }
        }
        // First, so the people speaking are the first numbers.
        add(transcript.uniqueSpeakers, .speaker, isName: true)
        if !segments.isEmpty {
            fields.append(Field(texts: segments.map(\.text), places: segments.map { .line(start: $0.start) }, language: transcript.language))
        }
        for translation in transcript.translations {
            let lines = segments.filter { translation.segments[$0.id] != nil }
            fields.append(Field(
                texts: lines.map { translation.segments[$0.id] ?? "" }, places: lines.map { .translation(start: $0.start) },
                language: translation.targetLanguage
            ))
        }
        let language = transcript.language
        add([content.title, content.aiTitle].compactMap { $0 }, .title, language: language, isName: true)
        add([Self.sourceName(transcript.sourceURL)].compactMap { $0 }, .fileName, language: language, isName: true)
        add([content.shortSummary, transcript.summary?.text].compactMap { $0 }, .summary)
        add((transcript.chapterList + (transcript.summary?.chapters ?? [])).map(\.title), .chapter)
        add(transcript.summary?.actionItems ?? [], .actionItem)
        add((transcript.actionItems ?? []).flatMap { [$0.task, $0.dueDate, $0.assignee].compactMap { $0 } }, .actionItem)
        add(content.takeNotes.map(\.text), .note, isTyped: true)
        add(content.segmentNotes.sorted { $0.key < $1.key }.map(\.value), .note, isTyped: true)
        add(content.labels, .label, language: language, isName: true)
        add((transcript.chatHistory ?? []).map(\.text), .chat)
        for text in content.texts where !text.isEmpty { fields.append(Field(texts: [text], places: [.text], isPrompt: content.isPrompt)) }
        return fields
    }

    private static func sourceName(_ source: URL?) -> String? {
        source.map { $0.isFileURL ? $0.deletingPathExtension().lastPathComponent : ($0.absoluteString.removingPercentEncoding ?? $0.absoluteString) }
    }
}

/// Texts read as one, a line break between each two, with the way back to each.
struct PersonalDataChain: Sendable {
    let texts: [String]
    /// A title, a label or a file's name.
    let isName: Bool
    /// A note someone wrote by hand.
    let isTyped: Bool
    /// What goes to a language model, whose answer gets the words back: taking a word for a name costs little there.
    let isPrompt: Bool
    let text: PersonalDataText
    let words: [PersonalDataNames.Word]
    /// Whether a known name counts in lower case too: in a title or a file's name, in a few words someone typed, and in a text written
    /// without capitals, as some engines write it.
    let ignoresCase: Bool
    /// The two-letter code of the language, read only for a text that ignores case.
    let language: String?
    /// Where each text starts in the whole.
    let starts: [Int]

    init(_ texts: [String], isName: Bool = false, isTyped: Bool = false, isPrompt: Bool = false) {
        self.texts = texts
        self.isName = isName
        self.isTyped = isTyped
        self.isPrompt = isPrompt
        text = PersonalDataText(texts.joined(separator: "\n"))
        words = PersonalDataNames.words(of: text, splitsCamelCase: isName)
        let isLowercase = words.count >= 20
            ? words.count(where: \.isCapitalized) * 100 < words.count : !words.contains(where: \.isCapitalized)
        ignoresCase = isName || isLowercase || ((isTyped || isPrompt) && words.count < 40)
        language = ignoresCase && !isName ? TextLanguageGuess.dominantLanguage(of: text.string) : nil
        var start = 0
        starts = texts.map { piece in
            defer { start += piece.utf16.count + 1 }
            return start
        }
    }

    /// The text `offset` is in.
    func piece(at offset: Int) -> Int {
        var low = 0
        var high = starts.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle } else { high = middle }
        }
        return low
    }

    /// The texts with every match replaced. A number that runs over two of them leaves one placeholder where it starts, and another only
    /// in a text it was all of.
    func replacing(_ matches: [PersonalDataMatch], with placeholder: (PersonalDataMatch, String) -> String) -> [String] {
        var edits: [Int: [(range: Range<Int>, text: String)]] = [:]
        for match in matches {
            let stand = placeholder(match, text.substring(match.range))
            let first = piece(at: match.range.lowerBound), last = piece(at: match.range.upperBound - 1)
            for index in first...last {
                let length = texts[index].utf16.count
                let lower = max(0, match.range.lowerBound - starts[index]), upper = min(length, match.range.upperBound - starts[index])
                guard lower < upper else { continue }
                let rest = texts[index].utf16.count - (upper - lower)
                edits[index, default: []].append((lower..<upper, index == first || rest == 0 ? stand : ""))
            }
        }
        var out = texts
        for (index, pieces) in edits {
            let result = NSMutableString(string: texts[index])
            for edit in pieces.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
                result.replaceCharacters(in: NSRange(location: edit.range.lowerBound, length: edit.range.count), with: edit.text)
            }
            var text = result as String
            if pieces.contains(where: { $0.text.isEmpty && $0.range.lowerBound == 0 }) {
                text = String(text.drop { $0.isWhitespace || ".,;:)-–—…".contains($0) })
                if !text.contains(where: { $0.isLetter || $0.isNumber }) {
                    text = matches.first { piece(at: $0.range.upperBound - 1) == index }.map { placeholder($0, self.text.substring($0.range)) } ?? text
                }
            }
            out[index] = text
        }
        return out
    }
}

/// What a search found, and the way to the hidden copy.
public struct PersonalDataSearch: Sendable {
    /// Everything found, in reading order, whatever the person chooses to leave.
    public let findings: [PersonalDataFinding]
    /// False when the system's own list of names couldn't be asked, so only the names Parola knows were looked for.
    public let looksUpNames: Bool
    private let base: PersonalDataMask

    init(mask: PersonalDataMask, fields: [PersonalDataFinder.Field], chains: [PersonalDataChain], looksUpNames: Bool) {
        var mask = mask
        var places: [String: [PersonalDataPlace]] = [:]
        var first: [String: (kind: PersonalDataKind, text: String)] = [:]
        var order: [String] = []
        var unfinished: String?
        for (field, chain) in zip(fields, chains) {
            for match in field.isSpeaker ? mask.speakerMatches(chain) : mask.matches(in: chain) {
                if match.continues {
                    if unfinished == match.id { first[match.id]?.text += " " + chain.text.substring(match.range) }
                    continue
                }
                unfinished = first[match.id] == nil ? match.id : nil
                if first[match.id] == nil {
                    order.append(match.id)
                    first[match.id] = (match.kind, chain.text.substring(match.range))
                    if match.kind == .name { mask.number(match.key) }
                }
                places[match.id, default: []].append(field.places[min(chain.piece(at: match.range.lowerBound), field.places.count - 1)])
            }
        }
        findings = order.compactMap { id in
            first[id].map { found in
                PersonalDataFinding(
                    id: id, kind: found.kind, text: found.text.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                    placeholder: mask.placeholder(kind: found.kind, key: String(id.dropFirst(found.kind.rawValue.count + 1))),
                    places: places[id] ?? []
                )
            }
        }
        self.looksUpNames = looksUpNames
        base = mask
    }

    /// The mask that hides all of it but the findings named in `leaving`.
    public func mask(leaving kept: Set<PersonalDataFinding.ID> = []) -> PersonalDataMask {
        var mask = base
        mask.kept = kept
        return mask
    }

    /// How much is hidden once the findings named in `leaving` are left as they are.
    public func count(leaving kept: Set<PersonalDataFinding.ID> = []) -> PersonalDataCount {
        PersonalDataCount(findings.filter { !kept.contains($0.id) }, looksUpNames: looksUpNames)
    }
}
