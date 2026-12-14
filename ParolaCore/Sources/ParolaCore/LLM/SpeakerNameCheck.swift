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
/// the name in it, said by the right speaker, and the speaker must still be nobody.
public enum SpeakerNameCheck {
    static let longestName = 4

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
        var kept: [SpeakerNameSuggestion] = []
        for claim in claims {
            guard let suggestion = borneOut(claim, in: segments, words: words, labels: labels, unnamed: unnamed, guests: guests)
            else { continue }
            guard !isTaken(suggestion, by: named),
                  !dismissed.contains(where: { $0.matches(label: suggestion.label, name: suggestion.name) }) else { continue }
            if let index = kept.firstIndex(where: { $0.label == suggestion.label && sameName($0.name, suggestion.name) }) {
                if kept[index].evidence == .address, suggestion.evidence == .introduction { kept[index] = suggestion }
                continue
            }
            kept.append(suggestion)
        }
        let settled = withoutConflicts(kept)
        let order = Dictionary(labels.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return settled.sorted { (order[$0.label] ?? .max) < (order[$1.label] ?? .max) }
    }

    /// Whether a suggestion kept earlier still stands on the transcript as it is now: its speaker still nobody, its line
    /// still there and still said the way it was, and its name not given to another speaker since.
    public static func holds(_ suggestion: SpeakerNameSuggestion, in transcript: Transcript, unnamed: Set<String>) -> Bool {
        guard unnamed.contains(suggestion.label),
              let index = transcript.segments.firstIndex(where: { $0.id == suggestion.segmentID }) else { return false }
        let segments = transcript.segments
        let quote = SpeakerNameText.words(of: suggestion.quote)
        let words = SpeakerNameText.words(of: segments[index].text)
        guard SpeakerNameText.firstRun(of: quote, in: words) != nil,
              SpeakerNameText.firstRun(of: SpeakerNameText.words(of: suggestion.heard), in: quote) != nil,
              saysIt(suggestion.evidence, label: suggestion.label, at: index, in: segments) else { return false }
        let named = transcript.uniqueSpeakers.filter { !unnamed.contains($0) }
        return !isTaken(suggestion, by: named)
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
                  saysIt(claim.evidence, label: label, at: index, in: segments),
                  let at = SpeakerNameText.firstRun(of: name, in: texts, from: start),
                  at + name.count <= start + quote.count,
                  segment.text[words[at].range].first?.isUppercase == true,
                  claim.evidence == .introduction
                    ? introduces(in: segment.text, words: words, at: at, count: name.count)
                    : isCalled(in: segment.text, from: words[at], to: words[at + name.count - 1])
            else { continue }
            let excerpt = String(segment.text[words[start].range.lowerBound..<words[start + quote.count - 1].range.upperBound])
            return SpeakerNameSuggestion(
                label: label, name: guestName(for: heard, in: guests) ?? heard, heard: heard, quote: excerpt,
                segmentID: segment.id, evidence: claim.evidence
            )
        }
        return nil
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

    /// What a speaker says right before their own name, in the five languages the app speaks.
    static let introducedBy: [[String]] = [
        ["i", "m"], ["i", "am"], ["my", "name", "is"], ["my", "name", "s"], ["call", "me"], ["this", "is"],
        ["sono"], ["mi", "chiamo"], ["il", "mio", "nome", "è"], ["parla"],
        ["ich", "bin"], ["ich", "heiße"], ["ich", "heisse"], ["mein", "name", "ist"], ["hier", "ist"], ["hier", "spricht"],
        ["soy"], ["me", "llamo"], ["mi", "nombre", "es"], ["habla"],
        ["je", "suis"], ["je", "m", "appelle"], ["mon", "nom", "est"], ["c", "est"], ["ici"],
    ]
    /// What follows a name that opens a sentence to say it is the speaker's: "Anna here".
    static let introducedAfter: Set<String> = ["here", "speaking", "hier", "qui", "aquí", "ici"]
    private static let articles: Set<String> = ["der", "die", "la", "il", "el"]

    /// The speaker gives the name as theirs, "I'm Anna" or "Anna here"; a model also takes "Anna, are you there?" for one.
    private static func introduces(in text: String, words: [SpeakerNameText.Word], at: Int, count: Int) -> Bool {
        var before = words[..<at].map(\.text)
        if let last = before.last, articles.contains(last) { before.removeLast() }
        for phrase in introducedBy where before.count >= phrase.count && Array(before.suffix(phrase.count)) == phrase {
            if phrase == ["sono"], before.dropLast().last == "ci" { continue }
            return true
        }
        let end = at + count
        guard end < words.count, introducedAfter.contains(words[end].text),
              text[words[end - 1].range.upperBound..<words[end].range.lowerBound].allSatisfy(\.isWhitespace) else { return false }
        let opening = text[..<words[at].range.lowerBound].last { !$0.isWhitespace }
        return opening.map { ".?!:…".contains($0) } ?? true
    }

    /// A called name stands apart, as in "Anna, …" or "…, Anna?"; "I spoke to Anna yesterday" only mentions her.
    private static func isCalled(in text: String, from first: SpeakerNameText.Word, to last: SpeakerNameText.Word) -> Bool {
        let before = text[..<first.range.lowerBound].last { !$0.isWhitespace }
        let after = text[last.range.upperBound...].first { !$0.isWhitespace }
        if let after, ",?!;…—–".contains(after) { return true }
        let opensSentence = before.map { ",.?!;:…—–¿¡".contains($0) } ?? true
        let closesSentence = after.map { ".?!…".contains($0) } ?? true
        return opensSentence && closesSentence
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

    /// One name on two speakers, or two names on one: an introduction wins over an address; two of a kind drop both.
    private static func withoutConflicts(_ suggestions: [SpeakerNameSuggestion]) -> [SpeakerNameSuggestion] {
        let byLabel = Dictionary(grouping: suggestions.indices, by: { suggestions[$0].label })
        let byName = Dictionary(grouping: suggestions.indices, by: { SpeakerNameText.words(of: suggestions[$0].name) })
        func winners(_ group: [Int]) -> Set<Int> {
            let introductions = group.filter { suggestions[$0].evidence == .introduction }
            let contenders = introductions.isEmpty ? group : introductions
            return contenders.count == 1 ? Set(contenders) : []
        }
        let keptByLabel = byLabel.values.reduce(into: Set<Int>()) { $0.formUnion(winners($1)) }
        let keptByName = byName.values.reduce(into: Set<Int>()) { $0.formUnion(winners($1)) }
        return suggestions.indices.filter { keptByLabel.contains($0) && keptByName.contains($0) }.map { suggestions[$0] }
    }
}
