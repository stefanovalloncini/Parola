import Foundation

/// What a model said gives a speaker's name away, before any of it is checked.
public struct SpeakerNameClaim: Sendable, Hashable {
    public var label: String
    public var name: String
    public var line: String
    public var evidence: SpeakerNameSuggestion.Evidence

    public init(label: String, name: String, line: String, evidence: SpeakerNameSuggestion.Evidence) {
        self.label = label
        self.name = name
        self.line = line
        self.evidence = evidence
    }
}

/// Text cut into words the way names and quotes are compared: case, punctuation and spacing don't count.
enum SpeakerNameText {
    struct Word {
        let text: String
        let range: Range<String.Index>
    }

    static func split(_ text: String) -> [Word] {
        var found: [Word] = []
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character.isLetter || character.isNumber {
                if start == nil { start = index }
            } else if let open = start {
                found.append(word(text, open..<index))
                start = nil
            }
            index = text.index(after: index)
        }
        if let open = start { found.append(word(text, open..<text.endIndex)) }
        return found
    }

    private static func word(_ text: String, _ range: Range<String.Index>) -> Word {
        Word(text: String(text[range]).precomposedStringWithCanonicalMapping.lowercased(), range: range)
    }

    static func words(of text: String) -> [String] {
        split(text).map(\.text)
    }

    /// Where `needle` starts as a run of whole words in `haystack`.
    static func firstRun(of needle: [String], in haystack: [String], from start: Int = 0) -> Int? {
        guard !needle.isEmpty, needle.count <= haystack.count, start <= haystack.count - needle.count else { return nil }
        for offset in start...(haystack.count - needle.count) where Array(haystack[offset..<offset + needle.count]) == needle {
            return offset
        }
        return nil
    }
}

/// Keeps only the claims the transcript bears out. A model's word is never taken: the line must be in the transcript with
/// the name in it, said by the right speaker in the right shape, and the speaker must still be nobody.
public enum SpeakerNameCheck {
    static let longestName = 4
    static let longestQuote = 200

    /// The claims the transcript bears out, one name per speaker and one speaker per name, in the order the speakers
    /// first talk. `unnamed` holds the labels that may take a name; every other label in the transcript counts as named.
    public static func check(
        _ claims: [SpeakerNameClaim],
        in transcript: Transcript,
        unnamed: Set<String>,
        guests: [SpeakerCandidate] = [],
        dismissed: [DismissedSpeakerName] = []
    ) -> [SpeakerNameSuggestion] {
        let segments = transcript.segments
        let labels = transcript.uniqueSpeakers
        let named = labels.filter { !unnamed.contains($0) }
        let words = segments.map { SpeakerNameText.split($0.text) }
        let found = claims.compactMap { claim -> SpeakerNameSuggestion? in
            guard let suggestion = borneOut(claim, in: segments, words: words, labels: labels, unnamed: unnamed, guests: guests),
                  !isTaken(suggestion, by: named),
                  !dismissed.contains(where: { $0.matches(label: suggestion.label, name: suggestion.name) }) else { return nil }
            return suggestion
        }
        return settled(found, labels: labels)
    }

    /// What an entry keeps after a run: the suggestions it held and the ones just found, one per speaker and person,
    /// conflicts settled as in ``check(_:in:unnamed:guests:dismissed:)``. A fresh finding wins a tie with an older one.
    public static func merged(
        _ kept: [SpeakerNameSuggestion], with found: [SpeakerNameSuggestion], in transcript: Transcript
    ) -> [SpeakerNameSuggestion] {
        settled(kept + found, labels: transcript.uniqueSpeakers)
    }

    /// Whether a suggestion kept earlier still stands on the transcript as it is now, by the rules a new claim meets:
    /// its speaker still nobody, its line still there and said the same way, its name not given to another speaker since.
    public static func holds(_ suggestion: SpeakerNameSuggestion, in transcript: Transcript, unnamed: Set<String>) -> Bool {
        let segments = transcript.segments
        guard unnamed.contains(suggestion.label),
              let index = segments.firstIndex(where: { $0.id == suggestion.segmentID }) else { return false }
        let words = SpeakerNameText.split(segments[index].text)
        let texts = words.map(\.text)
        let quote = SpeakerNameText.words(of: suggestion.quote)
        let name = SpeakerNameText.words(of: suggestion.heard)
        guard let start = SpeakerNameText.firstRun(of: quote, in: texts),
              let at = SpeakerNameText.firstRun(of: name, in: texts, from: start), at + name.count <= start + quote.count,
              says(suggestion.evidence, label: suggestion.label, at: index, in: segments, words: words, name: at..<at + name.count)
        else { return false }
        return !isTaken(suggestion, by: transcript.uniqueSpeakers.filter { !unnamed.contains($0) })
    }

    // MARK: - One claim

    private static func borneOut(
        _ claim: SpeakerNameClaim,
        in segments: [TranscriptSegment],
        words split: [[SpeakerNameText.Word]],
        labels: [String],
        unnamed: Set<String>,
        guests: [SpeakerCandidate]
    ) -> SpeakerNameSuggestion? {
        let claimed = claim.label.trimmingCharacters(in: .whitespacesAndNewlines)
        // A name written where the label goes leaves the label to the quoted line; a wrong label still fails.
        let fromLine = !labels.contains(claimed)
        guard fromLine || unnamed.contains(claimed), let heard = cleanName(claim.name),
              !labels.contains(where: { sameName($0, heard) }) else { return nil }
        let name = SpeakerNameText.words(of: heard)
        let quote = SpeakerNameText.words(of: cleanLine(claim.line, labels: labels))
        guard SpeakerNameText.firstRun(of: name, in: quote) != nil else { return nil }
        for (index, segment) in segments.enumerated() {
            let words = split[index]
            let texts = words.map(\.text)
            guard let start = SpeakerNameText.firstRun(of: quote, in: texts),
                  let label = fromLine ? owner(claim.evidence, at: index, in: segments) : claimed, unnamed.contains(label),
                  let at = SpeakerNameText.firstRun(of: name, in: texts, from: start), at + name.count <= start + quote.count,
                  says(claim.evidence, label: label, at: index, in: segments, words: words, name: at..<at + name.count)
            else { continue }
            return SpeakerNameSuggestion(
                label: label, name: guestName(for: heard, in: guests) ?? heard, heard: heard,
                quote: sentences(of: segment.text, around: words[start].range.lowerBound..<words[start + quote.count - 1].range.upperBound,
                                 name: words[at].range.lowerBound..<words[at + name.count - 1].range.upperBound),
                segmentID: segment.id, evidence: claim.evidence
            )
        }
        return nil
    }

    /// Every rule a line must meet for its name to go to `label`, for a new claim and for a kept suggestion alike.
    private static func says(
        _ evidence: SpeakerNameSuggestion.Evidence, label: String, at index: Int, in segments: [TranscriptSegment],
        words: [SpeakerNameText.Word], name: Range<Int>
    ) -> Bool {
        let text = segments[index].text
        let first = words[name.lowerBound]
        let last = words[name.upperBound - 1]
        guard saysIt(evidence, label: label, at: index, in: segments), text[first.range].first?.isUppercase == true,
              !isPossessive(text, words: words, name: name), !isQuoted(text, before: first) else { return false }
        switch evidence {
        case .introduction: return introduces(in: text, words: words, name: name, at: index, in: segments)
        case .address: return isCalled(in: text, words: words, name: name)
        }
    }

    /// Who a line gives the name to: its own speaker for an introduction, the next speaker for an address.
    private static func owner(
        _ evidence: SpeakerNameSuggestion.Evidence, at index: Int, in segments: [TranscriptSegment]
    ) -> String? {
        guard let speaker = segments[index].speaker, !speaker.isEmpty else { return nil }
        switch evidence {
        case .introduction: return speaker
        case .address: return nextSpeaker(after: index, besides: speaker, in: segments)
        }
    }

    private static func nextSpeaker(after index: Int, besides speaker: String, in segments: [TranscriptSegment]) -> String? {
        segments[(index + 1)...].first { ($0.speaker.map { !$0.isEmpty } ?? false) && $0.speaker != speaker }?.speaker
    }

    /// An introduction is the speaker's own line; an address is someone else's, and the speaker talks next.
    private static func saysIt(
        _ evidence: SpeakerNameSuggestion.Evidence, label: String, at index: Int, in segments: [TranscriptSegment]
    ) -> Bool {
        guard let speaker = segments[index].speaker, !speaker.isEmpty else { return false }
        switch evidence {
        case .introduction:
            return speaker == label
        case .address:
            guard speaker != label else { return false }
            return nextSpeaker(after: index, besides: speaker, in: segments) == label
        }
    }

    // MARK: - The shape of the line

    /// What a speaker says right before their own name, in the five languages the app speaks.
    static let introducedBy: [[String]] = [
        ["i", "m"], ["i", "am"], ["my", "name", "is"], ["my", "name", "s"], ["call", "me"],
        ["sono"], ["io", "sono"], ["mi", "chiamo"], ["il", "mio", "nome", "è"], ["parla"],
        ["ich", "bin"], ["ich", "heiße"], ["ich", "heisse"], ["mein", "name", "ist"], ["hier", "spricht"],
        ["soy"], ["yo", "soy"], ["me", "llamo"], ["mi", "nombre", "es"], ["habla"],
        ["je", "suis"], ["je", "m", "appelle"], ["mon", "nom", "est"],
    ] + pointingAt
    /// Phrases that also bring in someone else ("This is Tom, our designer"), counted only after a greeting opening the turn.
    static let pointingAt: [[String]] = [
        ["this", "is"], ["c", "est"], ["voici"], ["ecco"], ["questo", "è"], ["questa", "è"], ["hier", "ist"], ["das", "ist"],
        ["ici"], ["este", "es"], ["esta", "es"],
    ]
    /// What may follow a name a pointing phrase gives as the speaker's, besides the end of the sentence: "Tom here", "Tom from support".
    static let pointedOn: Set<String> = [
        "here", "speaking", "from", "qui", "da", "dal", "dalla", "dallo", "hier", "von", "vom", "aus", "am",
        "ici", "de", "du", "des", "à", "aquí", "desde", "al",
    ]
    /// What follows a name that opens a sentence to say it is the speaker's: "Anna here".
    static let introducedAfter: Set<String> = ["here", "speaking", "hier", "qui", "aquí", "ici"]
    private static let articles: Set<String> = ["der", "die", "la", "il", "el"]
    private static let greetings: Set<String> = [
        "hi", "hello", "hey", "morning", "ciao", "salve", "buongiorno", "buonasera", "pronto", "hallo", "servus", "moin",
        "hola", "bonjour", "bonsoir", "salut", "coucou", "allô", "allo",
    ]
    private static let twoWordGreetings: Set<[String]> = [
        ["good", "morning"], ["good", "afternoon"], ["good", "evening"], ["guten", "tag"], ["guten", "morgen"],
        ["guten", "abend"], ["buenos", "días"], ["buenas", "tardes"], ["buenas", "noches"],
    ]
    private static let sentenceEnds: Set<Character> = [".", "?", "!", "…"]
    private static let apostrophes: Set<Character> = ["'", "’", "ʼ"]
    private static let quotationMarks: Set<Character> = ["\"", "“", "”", "«", "»", "„", "‟"]

    /// The speaker gives the name as theirs, the phrase opening a sentence or following a greeting: "Hi, I'm Anna", "Anna here".
    private static func introduces(
        in text: String, words: [SpeakerNameText.Word], name: Range<Int>, at index: Int, in segments: [TranscriptSegment]
    ) -> Bool {
        guard !asks(text, after: words[name.upperBound - 1]) else { return false }
        var phraseEnd = name.lowerBound
        if phraseEnd > 0, articles.contains(words[phraseEnd - 1].text) { phraseEnd -= 1 }
        let before = words[..<phraseEnd].map(\.text)
        for phrase in introducedBy where before.count >= phrase.count && Array(before.suffix(phrase.count)) == phrase {
            let opening = phraseEnd - phrase.count
            let opens = pointingAt.contains(phrase)
                ? followsGreeting(text, words: words, at: opening, openingTurn: true, index: index, in: segments)
                    && standsAlone(text, words: words, after: name.upperBound)
                : opensSentence(text, before: words[opening]) || followsGreeting(text, words: words, at: opening)
            if opens { return true }
        }
        let after = name.upperBound
        guard after < words.count, introducedAfter.contains(words[after].text),
              text[words[after - 1].range.upperBound..<words[after].range.lowerBound].allSatisfy(\.isWhitespace) else { return false }
        return opensSentence(text, before: words[name.lowerBound])
    }

    /// The sentence the word is in ends with a question mark.
    private static func asks(_ text: String, after word: SpeakerNameText.Word) -> Bool {
        text[word.range.upperBound...].first(where: sentenceEnds.contains) == "?"
    }

    /// The name ends its sentence, or runs straight on into where the speaker is or speaks from: "Tom.", "Tom from support".
    private static func standsAlone(_ text: String, words: [SpeakerNameText.Word], after end: Int) -> Bool {
        let next = text[words[end - 1].range.upperBound...].first { !$0.isWhitespace }
        guard let next, !sentenceEnds.contains(next) else { return true }
        return end < words.count && pointedOn.contains(words[end].text)
            && text[words[end - 1].range.upperBound..<words[end].range.lowerBound].allSatisfy(\.isWhitespace)
    }

    /// The word starts the line or follows the end of a sentence.
    private static func opensSentence(_ text: String, before word: SpeakerNameText.Word) -> Bool {
        let previous = text[..<word.range.lowerBound].last { !$0.isWhitespace }
        return previous.map(sentenceEnds.contains) ?? true
    }

    /// The word follows a greeting and a comma that open the sentence ("Ciao a tutti, sono"); with `openingTurn`, the turn too.
    private static func followsGreeting(
        _ text: String, words: [SpeakerNameText.Word], at opening: Int, openingTurn: Bool = false, index: Int = 0,
        in segments: [TranscriptSegment] = []
    ) -> Bool {
        guard opening > 0, text[..<words[opening].range.lowerBound].last(where: { !$0.isWhitespace }) == "," else { return false }
        var first = opening - 1
        while first > 0, !opensSentence(text, before: words[first]) { first -= 1 }
        guard opensSentence(text, before: words[first]), opening - first <= 4,
              text[words[first].range.lowerBound..<words[opening - 1].range.upperBound].allSatisfy({ $0 != "," }) else { return false }
        let clause = words[first..<opening].map(\.text)
        guard greetings.contains(clause[0]) || (clause.count >= 2 && twoWordGreetings.contains(Array(clause.prefix(2)))) else {
            return false
        }
        guard openingTurn else { return true }
        guard first == 0, text[..<words[0].range.lowerBound].allSatisfy({ !$0.isLetter && !$0.isNumber }) else { return false }
        let speaker = segments[index].speaker
        let previous = segments[..<index].last { ($0.speaker.map { !$0.isEmpty } ?? false) }
        return previous?.speaker != speaker
    }

    /// A called name opens a sentence ("Anna, …") or closes a question after a comma ("…, Anna?"); anywhere else it is mentioned.
    private static func isCalled(in text: String, words: [SpeakerNameText.Word], name: Range<Int>) -> Bool {
        let before = text[..<words[name.lowerBound].range.lowerBound].last { !$0.isWhitespace }
        let after = mark(after: words[name.upperBound - 1], in: text)
        if after == ",", before.map({ ".?!…¿¡".contains($0) }) ?? true { return !callsAnother(text, words: words, after: name.upperBound) }
        return before == "," && after == "?"
    }

    /// "Anna, Marco, which of you…" calls two people, and either may be the one who answers.
    private static func callsAnother(_ text: String, words: [SpeakerNameText.Word], after end: Int) -> Bool {
        end < words.count && text[words[end].range].first?.isUppercase == true && mark(after: words[end], in: text) == ","
    }

    private static func mark(after word: SpeakerNameText.Word, in text: String) -> Character? {
        text[word.range.upperBound...].first { !$0.isWhitespace }
    }

    /// "Tom's brother", "Tom Smith's idea": the name, or a capitalised word it runs on into, is someone else's thing.
    private static func isPossessive(_ text: String, words: [SpeakerNameText.Word], name: Range<Int>) -> Bool {
        var end = name.upperBound
        while end < words.count, text[words[end].range].first?.isUppercase == true,
              text[words[end - 1].range.upperBound..<words[end].range.lowerBound].allSatisfy(\.isWhitespace) {
            end += 1
        }
        return words[name.lowerBound..<end].contains { text[$0.range.upperBound...].first.map(apostrophes.contains) ?? false }
    }

    /// Inside quotation marks the line reports what someone else said.
    private static func isQuoted(_ text: String, before first: SpeakerNameText.Word) -> Bool {
        !text[..<first.range.lowerBound].filter(quotationMarks.contains).count.isMultiple(of: 2)
    }

    /// The whole sentences around the quote, so nothing that changes its sense is cut off; a long one is cut around the name.
    private static func sentences(of text: String, around quote: Range<String.Index>, name: Range<String.Index>) -> String {
        var lower = quote.lowerBound
        while lower > text.startIndex, !sentenceEnds.contains(text[text.index(before: lower)]) { lower = text.index(before: lower) }
        var upper = quote.upperBound
        while upper < text.endIndex, !sentenceEnds.contains(text[upper]) { upper = text.index(after: upper) }
        while upper < text.endIndex, sentenceEnds.contains(text[upper]) { upper = text.index(after: upper) }
        let whole = String(text[lower..<upper]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard whole.count > longestQuote else { return whole }
        let side = longestQuote / 2
        let start = text.index(name.lowerBound, offsetBy: -side, limitedBy: lower) ?? lower
        let end = text.index(name.upperBound, offsetBy: side, limitedBy: upper) ?? upper
        let wordStart = start == lower ? start : (text[start..<name.lowerBound].firstIndex(where: \.isWhitespace) ?? start)
        let wordEnd = end == upper ? end : (text[name.upperBound..<end].lastIndex(where: \.isWhitespace) ?? end)
        let middle = text[wordStart..<wordEnd].trimmingCharacters(in: .whitespacesAndNewlines)
        return (wordStart > lower ? "… " : "") + middle + (wordEnd < upper ? " …" : "")
    }

    private static func cleanName(_ raw: String) -> String? {
        let edges = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)
        let name = raw.trimmingCharacters(in: edges).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let words = SpeakerNameText.words(of: name)
        guard !words.isEmpty, words.count <= longestName, name.count <= 60,
              !name.contains(where: \.isNumber), name.contains(where: \.isLetter) else { return nil }
        return name
    }

    /// The line without the quotes around it or the speaker label a model copies in front of it.
    private static func cleanLine(_ raw: String, labels: [String]) -> String {
        var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for label in labels where line.hasPrefix(label) {
            let rest = line.dropFirst(label.count).drop(while: \.isWhitespace)
            if rest.first == ":" {
                line = String(rest.dropFirst())
                break
            }
        }
        return line
    }

    // MARK: - Who the name is

    /// The guest the suggestion names, when its name came from the guest list.
    public static func guest(for suggestion: SpeakerNameSuggestion, in guests: [SpeakerCandidate]) -> SpeakerCandidate? {
        guests.first { sameName($0.name, suggestion.name) }
    }

    /// A guest whose whole name it is, or the one guest whose first name it is.
    static func guestName(for heard: String, in guests: [SpeakerCandidate]) -> String? {
        let words = SpeakerNameText.words(of: heard)
        if let whole = guests.first(where: { SpeakerNameText.words(of: $0.name) == words }) { return whole.name }
        guard words.count == 1 else { return nil }
        let firstNames = guests.filter { SpeakerNameText.words(of: $0.name).first == words[0] }
        let distinct = Set(firstNames.map { SpeakerNameText.words(of: $0.name) })
        return distinct.count == 1 ? firstNames.first?.name : nil
    }

    static func sameName(_ one: String, _ other: String) -> Bool {
        SpeakerNameText.words(of: one) == SpeakerNameText.words(of: other)
    }

    /// One person for the conflict rules: "Anna" and "Anna Rossi" may be the same, so they count as one.
    private static func person(_ suggestion: SpeakerNameSuggestion) -> String {
        SpeakerNameText.words(of: suggestion.name).first ?? ""
    }

    /// Another speaker already carries the name, or a first name that may be theirs.
    private static func isTaken(_ suggestion: SpeakerNameSuggestion, by named: [String]) -> Bool {
        let candidates = [suggestion.name, suggestion.heard].map(SpeakerNameText.words(of:))
        return named.contains { label in
            let words = SpeakerNameText.words(of: label)
            return candidates.contains { name in
                name == words || (name.count == 1 && name.first == words.first) || (words.count == 1 && words.first == name.first)
            }
        }
    }

    // MARK: - Conflicts

    /// One per speaker and person (introduction, then fuller name, then later finding), conflicts settled, in speaking order.
    private static func settled(_ suggestions: [SpeakerNameSuggestion], labels: [String]) -> [SpeakerNameSuggestion] {
        var kept: [SpeakerNameSuggestion] = []
        for suggestion in suggestions {
            guard let index = kept.firstIndex(where: { $0.label == suggestion.label && person($0) == person(suggestion) }) else {
                kept.append(suggestion)
                continue
            }
            let held = kept[index]
            let stronger = (suggestion.evidence == .introduction) != (held.evidence == .introduction)
                ? suggestion.evidence == .introduction
                : SpeakerNameText.words(of: suggestion.name).count >= SpeakerNameText.words(of: held.name).count
            if stronger { kept[index] = suggestion }
        }
        let order = Dictionary(labels.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return withoutConflicts(kept).sorted { (order[$0.label] ?? .max) < (order[$1.label] ?? .max) }
    }

    /// One person on two speakers, or two people on one: an introduction wins over an address; two of a kind drop both.
    private static func withoutConflicts(_ suggestions: [SpeakerNameSuggestion]) -> [SpeakerNameSuggestion] {
        let byLabel = Dictionary(grouping: suggestions.indices, by: { suggestions[$0].label })
        let byPerson = Dictionary(grouping: suggestions.indices, by: { person(suggestions[$0]) })
        func winners(_ group: [Int]) -> Set<Int> {
            let introductions = group.filter { suggestions[$0].evidence == .introduction }
            let contenders = introductions.isEmpty ? group : introductions
            return contenders.count == 1 ? Set(contenders) : []
        }
        let keptByLabel = byLabel.values.reduce(into: Set<Int>()) { $0.formUnion(winners($1)) }
        let keptByPerson = byPerson.values.reduce(into: Set<Int>()) { $0.formUnion(winners($1)) }
        return suggestions.indices.filter { keptByLabel.contains($0) && keptByPerson.contains($0) }.map { suggestions[$0] }
    }
}
