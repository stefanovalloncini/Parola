import Foundation

/// Who the names in a text belong to, so one person is the same [NAME 1] whether the text says the full name, the first name or the
/// surname.
struct PersonalDataNames: Sendable {
    /// A word of the text and where it stands.
    struct Word: Sendable {
        var range: Range<Int>
        /// Without case or accents.
        var folded: String
        var isCapitalized: Bool
        /// False in a script without capitals, such as Arabic, where a missing one says nothing.
        var isCased: Bool
        var opensSentence: Bool
    }

    /// How sure Parola is that a name belongs in this text.
    enum Source: Int, Sendable, Comparable {
        case speaker
        case directory
        case heard

        static func < (lhs: Source, rhs: Source) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    struct Person: Sendable {
        let key: String
        var source: Source
        /// The ways the whole name is written, each as its words.
        var forms: [[String]]
        /// Words of the name that say nobody's on their own.
        var tied: Set<String> = []
    }

    private(set) var people: [Person] = []
    /// Where in ``people`` each written name is.
    private var byForm: [[String]: Int] = [:]
    /// Every word of every name.
    private var known: Set<String> = []
    private var byFirstWord: [String: [Int]] = [:]
    /// The person a single word of a name stands for, settled by ``settle(with:)``.
    private var single: [String: (key: String, source: Source)] = [:]
    /// Names in a script without spaces, found as they are written.
    private var unspaced: [(text: String, key: String)] = []
    /// Words a text with capitals also writes without one: at the start of a sentence they may be no name.
    private var ordinary: Set<String> = []
    /// Whole names as an address or a hashtag writes them: giuliaferri, ferrigiulia.
    private var joined: [String: String] = [:]
    /// An initial and a surname as a handle writes them, which can be a word anywhere else: price for Paul Rice.
    private var handles: [String: String] = [:]

    // MARK: - Words

    /// The words of a text. In a title or a file name, `GiuliaFerri` is two.
    static func words(of text: PersonalDataText, splitsCamelCase: Bool = false) -> [Word] {
        var words: [Word] = []
        var current = ""
        var start = 0
        var offset = 0
        var opensSentence = true
        func close(at end: Int) {
            guard !current.isEmpty else { return }
            words.append(Word(
                range: start..<end, folded: folded(current), isCapitalized: current.first?.isUppercase == true,
                isCased: current.first?.isCased == true, opensSentence: opensSentence
            ))
            opensSentence = false
            current = ""
        }
        for character in text.string {
            if character.isLetter {
                if splitsCamelCase, character.isUppercase, current.last?.isLowercase == true { close(at: offset) }
                if current.isEmpty { start = offset }
                current.append(character)
            } else {
                close(at: offset)
                if ".!?…".contains(character) { opensSentence = true }
            }
            offset += character.utf16.count
        }
        close(at: offset)
        return words
    }

    static func folded(_ word: String) -> String {
        if word.utf8.allSatisfy({ $0 < 0x80 }) { return word.lowercased() }
        return word.replacingOccurrences(of: "ß", with: "ss").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Adds two to four words in a row with a capital, which in a language that keeps capitals for names is one: a person's, a company's or a
    /// place's. Only for a language whose names can't be looked up. "Ciao Marta" adds nothing once Marta is known.
    mutating func addCapitalized(in text: PersonalDataText, words: [Word]) {
        // A word with a capital inside a sentence too is no mere opening.
        let inside = Set(words.filter { $0.isCapitalized && !$0.opensSentence }.map(\.folded))
        for (name, first) in Self.capitalized(in: text, words: words) {
            let opening = first.flatMap { inside.contains($0) ? nil : $0 }
            let new = Set(Self.words(of: PersonalDataText(name)).map(\.folded)).subtracting(known).subtracting(PersonalDataFirstNames.openers)
            if !new.isSubset(of: [opening].compactMap { $0 }) { add(name, from: .heard, tied: Set([opening].compactMap { $0 })) }
        }
    }

    private static func capitalized(in text: PersonalDataText, words: [Word]) -> [(name: String, opening: String?)] {
        var found: [(name: String, opening: String?)] = []
        var index = 0
        while index < words.count {
            var last = index
            while words[index].isCapitalized, words[index].folded.count > 1, last + 1 < words.count, last - index < 3, words[last + 1].isCapitalized,
                  !words[last + 1].opensSentence, words[last + 1].folded.count > 1, !PersonalDataFirstNames.openers.contains(words[last + 1].folded),
                  text.substring(words[last].range.upperBound..<words[last + 1].range.lowerBound).allSatisfy({ $0.isWhitespace || $0 == "-" }) {
                last += 1
            }
            if last > index {
                let name = text.substring(words[index].range.lowerBound..<words[last].range.upperBound)
                found.append((name, words[index].opensSentence ? words[index].folded : nil))
            }
            index = last + 1
        }
        return found
    }

    // MARK: - Who is known

    /// Labels Parola or another program gives a voice nobody named.
    private static let unnamed = PersonalDataPattern(
        #"^\s*(?:(?:speaker|voice|spk|guest|participant|unknown|sprecher(?:in)?|stimme|gast|hablante|orador|voz|invitado|interlocutore|parlante|voce|ospite|intervenant|locuteur|voix|invit[eé])[\s_\-]*(?:\d+|[a-z])?|\d+|me|io|yo|moi|ich)\s*$"#
    )

    static func isUnnamed(_ label: String) -> Bool { unnamed.isFound(in: label) }

    /// Parts that join a name and say nobody's.
    private static let particles: Set<String> = [
        "de", "di", "da", "do", "dos", "das", "del", "della", "dello", "dei", "degli", "la", "le", "lo", "las", "los", "el", "al", "du", "des",
        "von", "van", "der", "den", "dem", "ter", "ten", "zu", "zum", "zur", "bin", "ibn", "abu", "san", "santa", "saint", "und", "and",
        "the", "of", "mr", "mrs", "ms", "miss", "dr", "prof", "sig", "dott", "ing", "avv", "herr", "frau", "sr", "sra", "jr",
    ]

    /// Particles that are first names too: Al Moreno, Van Tran.
    private static let namesToo: Set<String> = ["al", "lo", "van"]

    /// The words a name can be known by on its own. Of a speaker or someone in the directory a first name counts however short it is.
    private static func parts(of form: [String], source: Source) -> [String] {
        guard form.count > 1 else { return form }
        return form.enumerated().filter { position, word in
            if particles.contains(word) { return source != .heard && position == 0 && namesToo.contains(word) }
            return word.count > (source == .heard ? 2 : 1)
        }.map(\.element)
    }

    /// Whether a part of a name is as likely a word, as the Lo of Lo Presti and the surname Ho are in Italian.
    private static func isDoubtful(_ part: String, of form: [String]) -> Bool {
        form.count > 1 && (part == "lo" || (part.count <= 2 && part != form[0]))
    }

    /// `tied` are the words of the name that may be nobody's: they are hidden with the rest of it and never alone.
    mutating func add(_ name: String, from source: Source, tied: Set<String> = []) {
        // A guest without a name in the calendar goes by their address, whose domain is nobody's name.
        let written = name.contains("@") ? String(name.prefix { $0 != "@" }) : name.replacing(/['’]s$/, with: "")
        guard !Self.isUnnamed(written) else { return }
        if written.unicodeScalars.contains(where: Self.isUnspaced) {
            let text = written.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count > 1, !unspaced.contains(where: { $0.text == text }) { unspaced.append((text, text)) }
            return
        }
        var form = Self.words(of: PersonalDataText(written), splitsCamelCase: name.contains("@")).map(\.folded)
        while source == .heard, form.count > 1, PersonalDataFirstNames.openers.contains(form[0]) { form.removeFirst() }
        guard form.contains(where: { $0.count > 1 && (source != .heard || !Self.particles.contains($0)) }) else { return }
        known.formUnion(form)
        if let index = byForm[form] {
            people[index].source = min(people[index].source, source)
            return
        }
        if source == .heard, let person = person(as: form) {
            if people[person].forms.contains(where: { form.allSatisfy($0.contains) }) { return }
            if people[person].forms.count == 1 {
                people[person].forms.append(form)
                byForm[form] = person
                return
            }
        }
        byForm[form] = people.count
        // Sun-hee Bae is Sun-hee too, whose halves are words of their own.
        let hyphenated = written.split(whereSeparator: \.isWhitespace).filter { $0.contains("-") }
            .map { Self.words(of: PersonalDataText(String($0))).map(\.folded) }.filter { $0.count > 1 && $0.count < form.count }
        people.append(Person(
            key: form.joined(separator: " "), source: source, forms: [form] + hyphenated, tied: tied
        ))
    }

    /// The one person a name heard in the text can already stand for: "Giulia" for Giulia Ferri, or Giulia Ferri for a speaker called Giulia.
    private func person(as form: [String]) -> Int? {
        let matching = people.indices.filter { index in
            people[index].forms.contains { known in
                form.allSatisfy(known.contains) || (known.count == 1 && form.first == known[0])
            }
        }
        return matching.count == 1 ? matching[0] : nil
    }

    static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        (0x3040...0x30FF).contains(scalar.value) || (0x3400...0x9FFF).contains(scalar.value) || (0xAC00...0xD7AF).contains(scalar.value)
            || (0x0E00...0x0E7F).contains(scalar.value) || (0x20000...0x323AF).contains(scalar.value)
    }

    /// Reads the texts once more to decide who a first name alone stands for: a speaker before anyone else, then someone whose
    /// whole name the texts hold, then the one person known by it. Two people it fits equally share a number of its own.
    mutating func settle(with texts: [PersonalDataChain], namedAtStart: Set<String>) {
        byFirstWord = [:]
        for (index, person) in people.enumerated() {
            for form in person.forms { byFirstWord[form[0], default: []].append(index) }
        }
        var lowercase: Set<String> = []
        var present: Set<Int> = []
        for text in texts {
            let words = text.words
            for (position, word) in words.enumerated() {
                if !word.isCapitalized, word.isCased, !text.ignoresCase, !text.isPrompt { lowercase.insert(word.folded) }
                for index in byFirstWord[word.folded] ?? [] {
                    for form in people[index].forms where form.count > 1 && Self.reads(form, in: words, at: position) { present.insert(index) }
                }
            }
        }
        ordinary = ordinary.union(lowercase).subtracting(namedAtStart)
        var owners: [String: [Int]] = [:]
        var doubtful: Set<String> = []
        joined = [:]
        handles = [:]
        for (index, person) in people.enumerated() {
            for form in person.forms {
                for part in Self.parts(of: form, source: person.source) where !person.tied.contains(part) {
                    if owners[part]?.last != index { owners[part, default: []].append(index) }
                    if Self.isDoubtful(part, of: form) { doubtful.insert(part) }
                }
                guard form.count > 1, let first = form.first, let last = form.last else { continue }
                for whole in [form.joined(), last + form.dropLast().joined()] where whole.count > 5 && joined[whole] == nil { joined[whole] = person.key }
                if last.count > 3 { handles[String(first.prefix(1)) + last] = person.key }
            }
        }
        single = owners.reduce(into: [:]) { result, entry in
            let (part, indices) = entry
            let speakers = indices.filter { people[$0].source == .speaker }
            let named = indices.filter(present.contains)
            let choice = [speakers, named, indices].first { !$0.isEmpty } ?? []
            let source = indices.map { people[$0].source }.min() ?? .heard
            result[part] = (choice.count == 1 ? people[choice[0]].key : part, doubtful.contains(part) ? max(source, .directory) : source)
        }
    }

    private static func reads(_ form: [String], in words: [Word], at position: Int) -> Bool {
        guard position + form.count <= words.count else { return false }
        for (offset, part) in form.enumerated() {
            guard words[position + offset].folded == part else { return false }
            if offset > 0, words[position + offset].range.lowerBound - words[position + offset - 1].range.upperBound > 3 { return false }
        }
        return true
    }

    // MARK: - Finding them

    /// The names in a chain, whose ``PersonalDataChain/ignoresCase`` says whether one in lower case counts.
    func matches(in chain: PersonalDataChain) -> [PersonalDataMatch] {
        let text = chain.text, words = chain.words
        var found: [(range: Range<Int>, key: String, last: Int)] = []
        var position = 0
        while position < words.count {
            guard let hit = name(in: chain, at: position) else {
                position += 1
                continue
            }
            let range = words[position].range.lowerBound..<words[position + hit.count - 1].range.upperBound
            join(&found, range: range, key: hit.key, first: position, count: hit.count, words: words, text: text)
            position += hit.count
        }
        let names = found.map { PersonalDataMatch(range: opening($0.range, in: text), kind: .name, key: $0.key) }
        return names + unspacedNames(in: text)
    }

    private func name(in chain: PersonalDataChain, at position: Int) -> (key: String, count: Int)? {
        let words = chain.words
        let word = words[position]
        var whole: (key: String, count: Int)?
        for index in byFirstWord[word.folded] ?? [] {
            for form in people[index].forms where form.count > max(1, whole?.count ?? 1) && Self.reads(form, in: words, at: position) {
                whole = (people[index].key, form.count)
            }
        }
        if let whole { return whole }
        if let key = joined[word.folded] ?? handle(word, in: chain.text) { return (key, 1) }
        guard let owner = single[word.folded] ?? possessive(word.folded) else { return nil }
        guard word.isCapitalized || !word.isCased || PersonalDataFirstNames.isOnlyAName(word.folded) || readsAsName(word, of: owner.source, in: chain) else {
            return nil
        }
        // "Rose" opens a sentence as a flower as easily as a person, and "Rose, …" calls one; a speaker's own name is hidden either way.
        if owner.source != .speaker, word.isCapitalized, word.opensSentence, ordinary.contains(word.folded), !chain.ignoresCase,
           chain.text.after(word.range.upperBound, 1) != "," { return nil }
        return (owner.key, 1)
    }

    /// Whether a known name in lower case is one in this text, and not the word it is spelled like.
    private func readsAsName(_ word: Word, of source: Source, in chain: PersonalDataChain) -> Bool {
        guard chain.ignoresCase else { return false }
        if chain.isName { return true }
        guard !PersonalDataFirstNames.isShortWord(word.folded, in: chain.language) else { return false }
        let isAlsoWord = PersonalDataFirstNames.alsoWords.contains(word.folded)
        if source == .speaker, chain.isTyped || chain.isPrompt { return true }
        if source == .directory, chain.isPrompt { return !isAlsoWord }
        return !ordinary.contains(word.folded) && (source == .speaker || !isAlsoWord)
    }

    private func handle(_ word: Word, in text: PersonalDataText) -> String? {
        guard let key = handles[word.folded] else { return nil }
        let isHandle = text.before(word.range.lowerBound, 1).contains { "@/#_".contains($0) }
            || text.after(word.range.upperBound, 1).contains { $0 == "_" || $0.isNumber }
        return isHandle ? key : nil
    }

    /// "Giulias Auto": German adds the s without an apostrophe.
    private func possessive(_ word: String) -> (key: String, source: Source)? {
        guard word.count > 3, word.hasSuffix("s") else { return nil }
        return single[String(word.dropLast())]
    }

    /// Two parts of one name side by side, or with a middle name between them, are one name.
    private func join(
        _ found: inout [(range: Range<Int>, key: String, last: Int)], range: Range<Int>, key: String, first: Int, count: Int,
        words: [Word], text: PersonalDataText
    ) {
        if let before = found.last, before.key == key, first - before.last <= 2 {
            let between = text.substring(before.range.upperBound..<range.lowerBound)
            let isMiddleName = first - before.last == 1 || words[before.last + 1].isCapitalized
            // "Ciao Giulia" and "Giulia arriva" are two lines about her, with a full stop between them or not.
            let isRepeated = words[first..<(first + count)].contains { again in
                words[...before.last].reversed().prefix { $0.range.lowerBound >= before.range.lowerBound }.contains { $0.folded == again.folded }
            }
            if isMiddleName, !isRepeated, between.allSatisfy({ $0.isLetter || $0.isWhitespace || "-'’.".contains($0) }),
               !Self.sentenceEnd.isFound(in: between) {
                found[found.count - 1] = (before.range.lowerBound..<range.upperBound, key, first + count - 1)
                return
            }
        }
        found.append((range, key, first + count - 1))
    }

    /// A full stop with a space or a line break after it, unless it follows an initial.
    private static let sentenceEnd = PersonalDataPattern(#"(?:^|[^\p{L}.]|\p{L}{2})\.\s"#)

    private static let opening = PersonalDataPattern(#"(?<![\p{L}\p{N}])(?:(?:\p{Lu}\.\s?){1,3}|(?:D|O|L|Dell|Dall)['’])$"#, caseSensitive: true)

    /// Takes in the initials before a surname, as in G. Ferri, and the D' of D'Angelo.
    private func opening(_ range: Range<Int>, in text: PersonalDataText) -> Range<Int> {
        let lead = text.before(range.lowerBound, 9)
        guard let start = Self.opening.lastStart(in: lead) else { return range }
        return (range.lowerBound - lead.utf16.count + start)..<range.upperBound
    }

    private func unspacedNames(in text: PersonalDataText) -> [PersonalDataMatch] {
        guard !unspaced.isEmpty else { return [] }
        let whole = text.string as NSString
        var matches: [PersonalDataMatch] = []
        for name in unspaced {
            var from = 0
            while from < whole.length {
                let hit = whole.range(of: name.text, range: NSRange(location: from, length: whole.length - from))
                guard hit.location != NSNotFound else { break }
                matches.append(PersonalDataMatch(range: hit.location..<(hit.location + hit.length), kind: .name, key: name.key))
                from = hit.location + hit.length
            }
        }
        return matches
    }
}
