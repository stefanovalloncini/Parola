import Foundation

/// What the search has seen, so a number the transcript introduces as a phone is hidden in the summary too, where nothing says it is one.
struct PersonalDataSeen: Sendable {
    /// Phones, cards and identity numbers by their digits.
    var numbers: [String: PersonalDataMatch] = [:]
    /// Streets and e-mail addresses as they were written.
    var phrases: [String: (kind: PersonalDataKind, key: String)] = [:]
    fileprivate var phrasePattern: PersonalDataPattern?
    /// The transcript is written without capitals, so its lines are read that way wherever they are quoted.
    var isLowercase = false
}

/// Makes the hidden copy: the same content with a placeholder for everything a search found, and for anything of the same kind it sees on
/// the way. The original is never changed.
public struct PersonalDataMask: Sendable {
    let rules: PersonalDataRules
    let names: PersonalDataNames
    private var seen: PersonalDataSeen
    private var numbers: [String: Int]
    var kept: Set<PersonalDataFinding.ID> = []
    private let always: PersonalDataPattern?

    init(rules: PersonalDataRules, names: PersonalDataNames, after earlier: PersonalDataMask?) {
        self.rules = rules
        self.names = names
        seen = earlier?.seen ?? PersonalDataSeen()
        numbers = earlier?.numbers ?? [:]
        let words = rules.words.sorted { $0.count > $1.count }.map(Self.ownWord).filter { !$0.isEmpty }
        always = words.isEmpty ? nil : PersonalDataPattern(words.joined(separator: "|"))
    }

    /// Words as they were written, whatever stands between them: a space, a line break, or the dash of a file name.
    private static func pattern(for words: String, between: String = #"[\s_\-]{1,3}"#) -> String {
        words.split { $0.isWhitespace || $0 == "_" }.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: between)
    }

    /// One of the person's own words with the forms it takes: written as one word, inside a capitalized one, with an s or a number after it.
    private static func ownWord(_ words: String) -> String {
        let pattern = pattern(for: words, between: #"[\s_.\-]{0,3}"#)
        guard let first = words.first(where: { !$0.isWhitespace }), let last = words.last(where: { !$0.isWhitespace }) else { return "" }
        // A script without spaces has no edge to look for.
        if words.unicodeScalars.contains(where: PersonalDataNames.isUnspaced) { return pattern }
        let before = first.isLetter ? #"(?:(?<!\p{L})|(?-i:(?<=\p{Ll})(?=\p{Lu})))"# : #"(?<![\p{L}\p{N}])"#
        let after = last.isLetter ? #"(?:['’]?s)?(?:(?!\p{L})|(?-i:(?<=\p{Ll})(?=\p{Lu})))"# : #"(?![\p{L}\p{N}])"#
        return before + pattern + after
    }

    /// The word of the person's list that `written` is a form of, so that all its forms are one finding.
    private func ownWord(of written: String) -> String {
        func plain(_ text: String) -> String { PersonalDataNames.folded(text).filter { $0.isLetter || $0.isNumber } }
        let form = plain(written)
        return rules.words.map(plain).filter { !$0.isEmpty && form.hasPrefix($0) }.max { $0.count < $1.count } ?? form
    }

    // MARK: - Finding

    /// Remembers the numbers, streets and addresses of a text for the ones read after it.
    mutating func learn(from chain: PersonalDataChain, isTranscript: Bool = false) {
        if isTranscript, chain.ignoresCase, chain.words.count >= 20 { seen.isLowercase = true }
        let found = written(in: chain.text)
        let split = Set(found.filter(\.continues).map(\.id))
        for match in found {
            switch match.kind {
            case .phone, .card, .idNumber, .iban:
                let said = chain.text.substring(match.range)
                let digits = Self.digits(said)
                if digits.count >= 6 { seen.numbers[digits] = match }
                if match.key.count >= 6, match.key.allSatisfy(\.isNumber) { seen.numbers[match.key] = match }
                let lines = said.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) }
                // Half a number is still telling where it stands alone, as in the copy of one turn.
                if lines.count > 1 || split.contains(match.id) {
                    for part in lines where Self.isTelling(part) { seen.phrases[part] = (match.kind, match.key) }
                }
            case .email:
                seen.phrases[chain.text.substring(match.range)] = (.email, match.key)
            case .address:
                for street in PersonalDataWriting.streets(in: chain.text.substring(match.range)) { seen.phrases[street] = (.address, match.key) }
            case .name, .word:
                break
            }
        }
        rebuildPhrases()
    }

    mutating func learn(addresses: [String]) {
        for address in addresses { seen.phrases[address] = (.address, PersonalDataWriting.key(of: address)) }
        rebuildPhrases()
    }

    private mutating func rebuildPhrases() {
        let phrases = seen.phrases.keys.map { Self.pattern(for: $0) }.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        seen.phrasePattern = phrases.isEmpty
            ? nil : PersonalDataPattern(#"(?<![\p{L}\p{N}])(?:"# + phrases.joined(separator: "|") + #")(?![\p{L}\p{N}])"#)
    }

    /// Whether part of a number says enough on its own: four digits or more that are no year.
    private static func isTelling(_ part: String) -> Bool {
        let digits = digits(part)
        guard !digits.isEmpty else { return part.split(whereSeparator: \.isWhitespace).count >= 4 }
        return digits.count >= 4 && !(part.count == 4 && ("1800"..."2199").contains(digits))
    }

    private static func digits(_ written: String) -> String { written.compactMap { $0.wholeNumberValue.map(String.init) }.joined() }

    /// What the patterns alone find.
    private func written(in text: PersonalDataText) -> [PersonalDataMatch] {
        PersonalDataWriting.emails(in: text) + PersonalDataWriting.addresses(in: text) + PersonalDataNumbers(text: text).matches()
    }

    /// Everything to hide in a text; `dropsKept` leaves out what the person chose to leave.
    func matches(in chain: PersonalDataChain, dropsKept: Bool = false) -> [PersonalDataMatch] {
        let text = chain.text
        var found = written(in: text) + seenAgain(in: text)
        if rules.kinds.contains(.name) {
            found += names.matches(in: chain)
            if !chain.ignoresCase { found += quotedNames(in: chain) }
        }
        if let always {
            found += always.ranges(in: text).map {
                PersonalDataMatch(range: $0, kind: .word, key: ownWord(of: text.substring($0)))
            }
        }
        return PersonalDataMatch.merged(found.filter { rules.hides($0.kind) && !(dropsKept && kept.contains($0.id)) })
    }

    /// A title in one of the numbered passages Ask Library sends.
    private static let title = PersonalDataPattern(#"(?:^|\n)\[\d+\] ([^\n]+) — "#)
    private static let line = PersonalDataPattern(#"(?:^|\n)(?:[^\n]{0,80}?:\s+)?([^\n]+)"#)

    /// The names in lower case in what a text with capitals quotes: a title, or a line of a transcript that has none.
    private func quotedNames(in chain: PersonalDataChain) -> [PersonalDataMatch] {
        guard seen.isLowercase || chain.isPrompt else { return [] }
        let titles = chain.isPrompt ? Self.title.ranges(in: chain.text, group: 1) : []
        let all = Self.line.ranges(in: chain.text, group: 1)
        var lines = all.filter { !chain.text.substring($0).contains(where: \.isUppercase) }
        if !seen.isLowercase, lines.count * 5 < all.count * 3 { lines = [] }
        return (titles.map { ($0, true) } + lines.map { ($0, false) }).flatMap { range, isName in
            names.matches(in: PersonalDataChain([chain.text.substring(range)], isName: isName)).map { match in
                var match = match
                match.range = (match.range.lowerBound + range.lowerBound)..<(match.range.upperBound + range.lowerBound)
                return match
            }
        }
    }

    private func seenAgain(in text: PersonalDataText) -> [PersonalDataMatch] {
        var found: [PersonalDataMatch] = []
        if !seen.numbers.isEmpty {
            found += PersonalDataNumbers(text: text).matches(known: { digits in
                if let match = seen.numbers[digits] { return match }
                guard digits.count >= 7 else { return nil }
                return seen.numbers[PersonalDataNumbers.phoneKey(of: digits)].flatMap { $0.kind == .phone ? $0 : nil }
            })
        }
        if let pattern = seen.phrasePattern {
            for range in pattern.ranges(in: text) {
                let written = text.substring(range)
                let known = seen.phrases[written] ?? seen.phrases.first {
                    PersonalDataNames.folded($0.key) == PersonalDataNames.folded(written)
                }?.value
                guard let known else {
                    found.append(PersonalDataMatch(range: range, kind: .address, key: PersonalDataNames.folded(written)))
                    continue
                }
                found.append(PersonalDataMatch(range: range, kind: known.kind, key: known.key))
            }
        }
        return found
    }

    /// A speaker's label is a name as a whole, unless it is Parola's own "Speaker 2".
    func speakerMatches(_ chain: PersonalDataChain, dropsKept: Bool = false) -> [PersonalDataMatch] {
        let found = matches(in: chain, dropsKept: dropsKept)
        guard let name = found.first(where: { $0.kind == .name }) else { return found }
        return [PersonalDataMatch(range: 0..<chain.text.length, kind: .name, key: name.key)]
    }

    // MARK: - Placeholders

    /// Gives a person the next number, once.
    mutating func number(_ key: String) {
        if numbers[key] == nil { numbers[key] = numbers.count + 1 }
    }

    func placeholder(kind: PersonalDataKind, key: String) -> String {
        rules.placeholders.text(kind, number: kind == .name ? numbers[key] ?? numbers.count + 1 : nil)
    }

    // MARK: - The hidden copy

    /// `texts` with everything found replaced, read as one text.
    func hiding(_ texts: [String], isName: Bool = false, isTyped: Bool = false) -> [String] {
        let chain = PersonalDataChain(texts, isName: isName, isTyped: isTyped)
        return chain.replacing(matches(in: chain, dropsKept: true)) { match, _ in placeholder(kind: match.kind, key: match.key) }
    }

    /// `text` with everything found replaced.
    public func hiding(_ text: String) -> String { hiding([text])[0] }

    /// A title, a label or a file's name with everything found replaced.
    public func hiding(name: String) -> String { hiding([name], isName: true)[0] }

    private func hiding(speaker: String) -> String {
        let chain = PersonalDataChain([speaker], isName: true)
        return chain.replacing(speakerMatches(chain, dropsKept: true)) { match, _ in placeholder(kind: match.kind, key: match.key) }[0]
    }

    /// The hidden copy of all of it.
    public func hiding(_ content: PersonalDataContent) -> PersonalDataContent {
        var out = content
        out.transcript = hiding(content.transcript)
        out.title = content.title.map(hiding(name:))
        out.aiTitle = content.aiTitle.map(hiding(name:))
        out.shortSummary = content.shortSummary.map { hiding($0) }
        out.labels = content.labels.map(hiding(name:))
        out.takeNotes = hiding(content.takeNotes)
        out.segmentNotes = content.segmentNotes.mapValues { hiding([$0], isTyped: true)[0] }
        out.texts = content.texts.map { hiding($0) }
        return out
    }

    public func hiding(_ notes: [TakeNote]) -> [TakeNote] {
        notes.map { TakeNote(id: $0.id, time: $0.time, text: hiding([$0.text], isTyped: true)[0]) }
    }

    /// The hidden copy of a transcript, with everything in it that could name someone: speakers, word timings, translations, summary,
    /// chapters, action items, chat and the name of the file it came from.
    public func hiding(_ transcript: Transcript) -> Transcript {
        var out = transcript
        let labels = Set(transcript.segments.flatMap { [$0.speaker] + ($0.words ?? []).map(\.speaker) }.compactMap { $0 })
        let speakers = Dictionary(uniqueKeysWithValues: labels.map { ($0, hiding(speaker: $0)) })
        let texts = hiding(transcript.segments.map(\.text))
        // An edited line can keep the words it was heard with, so they are read on their own.
        let heard = transcript.segments.map { ($0.words ?? []).map(\.word).joined(separator: " ") }
        let words = heard.contains { !$0.isEmpty } ? hiding(heard) : heard
        for index in out.segments.indices {
            let segment = transcript.segments[index]
            out.segments[index].text = texts[index]
            out.segments[index].speaker = segment.speaker.map { speakers[$0] ?? $0 }
            out.segments[index].words = texts[index] == segment.text && words[index] == heard[index] && Self.letters(heard[index]) == Self.letters(segment.text)
                ? segment.words?.map { word in
                    var word = word
                    word.speaker = word.speaker.map { speakers[$0] ?? $0 }
                    return word
                }
                : nil
        }
        out.updateTranslations { translation in
            var translation = translation
            let lines = transcript.segments.map(\.id).filter { translation.segments[$0] != nil }
            let hidden = hiding(lines.map { translation.segments[$0] ?? "" })
            translation.segments = Dictionary(zip(lines, hidden), uniquingKeysWith: { first, _ in first })
            return translation
        }
        out.summary = transcript.summary.map(hiding(_:))
        out.chapters = transcript.chapters?.map(hiding(_:))
        out.actionItems = transcript.actionItems?.map { item in
            ActionItem(
                id: item.id, assignee: item.assignee.map(hiding(speaker:)), task: hiding(item.task), dueDate: item.dueDate.map { hiding($0) }
            )
        }
        out.chatHistory = transcript.chatHistory?.map {
            ChatMessage(id: $0.id, role: $0.role, text: hiding($0.text), createdAt: $0.createdAt, cutOff: $0.cutOff)
        }
        out.sourceURL = transcript.sourceURL.flatMap(hiding(source:))
        return out
    }

    /// An edited line keeps the words it was heard with, and a name corrected in it may be one nobody else knows.
    private static func letters(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    public func hiding(_ summary: Summary) -> Summary {
        var out = summary
        out.text = hiding(summary.text)
        out.chapters = summary.chapters.map(hiding(_:))
        out.actionItems = summary.actionItems.map { hiding($0) }
        return out
    }

    private func hiding(_ chapter: Chapter) -> Chapter {
        let title = hiding(chapter.title)
        // The id holds a digest of the title.
        return title == chapter.title ? chapter : Chapter(title: title, start: chapter.start)
    }

    /// A file keeps its hidden name and loses its folder, which names the account it is in; a link that holds something hidden goes.
    private func hiding(source: URL) -> URL? {
        guard source.isFileURL else {
            let link = source.absoluteString.removingPercentEncoding ?? source.absoluteString
            return hiding(name: link) == link ? source : nil
        }
        let name = hiding(name: source.deletingPathExtension().lastPathComponent)
        let file = URL(fileURLWithPath: "/" + name.replacingOccurrences(of: "/", with: "-"))
        return source.pathExtension.isEmpty ? file : file.appendingPathExtension(source.pathExtension)
    }
}
