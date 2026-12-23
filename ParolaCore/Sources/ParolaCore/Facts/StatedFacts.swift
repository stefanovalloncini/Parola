import Foundation
import NaturalLanguage

/// One thing a text states that can be compared without guessing, in the words it was stated in.
public struct StatedFact: Sendable, Hashable {
    public enum Kind: Sendable, Hashable, CaseIterable {
        case number, time, weekday, month, unit, address
    }

    public let kind: Kind
    public let text: String
}

/// The numbers, times, dates, amounts, links and addresses a text states, the same whether they were said in words or written in digits:
/// "half past five", "halb sechs", "5:30" and "17:30" are one time. Words are read in English, Italian, Spanish, French and German.
public struct StatedFacts: Sendable {
    /// A reading of a fact. Two texts state the same when one's readings hold the other's.
    enum Reading: Hashable, Sendable {
        case number(Double)
        /// Digits in a row, however they are grouped: phone numbers, codes, "twenty twenty-six".
        case digits(String)
        /// Minutes on a clock of twelve hours: nobody says which half of the day they mean.
        case time(Int)
        case weekday(Int)
        case month(Int)
        case unit(String)
        case address(String)
    }

    struct Claim: Sendable {
        var fact: StatedFact
        let range: Range<String.Index>
        /// It holds in another text that has every reading of any one of these.
        var ways: [[Reading]]
        /// It helps to match but is never missed itself: "one", "half", what a speaker took back.
        var isLoose = false
        var isWritten = false
        /// The same in digits, for a number or a time said in words.
        var digits: String?
    }

    private let text: String
    let claims: [Claim]
    let readings: Set<Reading>
    /// Whether the text's number words could be read, and not only its digits.
    public let readsWords: Bool
    /// The text's letters and digits alone, as written and without the words for a dot or an at sign, to tell an address someone spelled
    /// out from one made up.
    private let letters: [String]

    /// `language` is the text's own; nil reads digits, links and addresses only, as for any language but the five.
    public init(in text: String, language: String?) {
        let spoken = language.flatMap { SpokenNumbers.Language(rawValue: String($0.lowercased().prefix(2))) }
        var reader = FactReader(text: text, language: spoken)
        reader.read()
        self.text = text
        claims = reader.claims
        readings = reader.readings
        readsWords = spoken != nil
        letters = Self.letters(of: text)
    }

    /// The language `text` is in: its own where that is clear, since the one set for a take can be another, else `expected`.
    public static func language(of text: String, expecting expected: String? = nil) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, probability) = recognizer.languageHypotheses(withMaximum: 1).first else { return expected }
        let isClear = expected == nil ? probability >= 0.6 : probability >= 0.95 && text.filter(\.isLetter).count >= 20
        return isClear ? String(language.rawValue.prefix(2)) : expected
    }

    /// What this text states and `reply` doesn't, each once.
    public func lost(in reply: StatedFacts) -> [StatedFact] {
        unmatched(in: reply, comparesWords: readsWords && reply.readsWords)
    }

    /// What `reply` states and this text doesn't. Numbers count only when the words of both could be read.
    public func added(by reply: StatedFacts) -> [StatedFact] {
        reply.unmatched(in: self, comparesWords: readsWords && reply.readsWords).filter { readsWords && reply.readsWords || $0.kind == .address }
    }

    /// What `reply` states and this text doesn't, as a person reads it: "12 de abril" is one phrase.
    public func phrasesAdded(by reply: StatedFacts) -> [String] {
        let added = Set(added(by: reply).map { $0.text.lowercased() })
        var phrases: [Range<String.Index>] = []
        for claim in reply.claims.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) where added.contains(claim.fact.text.lowercased()) {
            if let last = phrases.last, reply.text[last.upperBound..<max(last.upperBound, claim.range.lowerBound)].count <= 4,
               !reply.text[last.upperBound..<max(last.upperBound, claim.range.lowerBound)].contains(where: { ".!?\n".contains($0) }) {
                phrases[phrases.count - 1] = last.lowerBound..<max(last.upperBound, claim.range.upperBound)
            } else {
                phrases.append(claim.range)
            }
        }
        var seen: Set<String> = []
        return phrases.map { String(reply.text[$0]) }.filter { seen.insert($0.lowercased()).inserted }
    }

    /// The text with every number and time that `reply` lost written in digits, which a translator copies where it gets words wrong; nil when that changes nothing.
    public func writingInDigits(lostIn reply: StatedFacts) -> String? {
        let lost = Set(lost(in: reply).map(\.text))
        var written = text
        for claim in claims.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            guard let digits = claim.digits, lost.contains(claim.fact.text) else { continue }
            written.replaceSubrange(claim.range, with: digits)
        }
        return written == text ? nil : written
    }

    private func unmatched(in other: StatedFacts, comparesWords: Bool) -> [StatedFact] {
        var seen: Set<String> = []
        return claims.filter { claim in
            guard !claim.isLoose, comparesWords || claim.isPlainlyWritten else { return false }
            return !claim.ways.contains { $0.allSatisfy(other.holds) }
        }
        .map(\.fact).filter { seen.insert($0.text.lowercased()).inserted }
    }

    private func holds(_ reading: Reading) -> Bool {
        if readings.contains(reading) { return true }
        guard case .address(let address) = reading else { return false }
        return Self.letters(of: address).contains { wanted in letters.contains { $0.contains(wanted) } }
    }

    /// The kinds of facts the text states.
    public var kinds: Set<StatedFact.Kind> { Set(claims.filter { !$0.isLoose }.map(\.fact.kind)) }

    /// `text` in lowercase and without accents.
    package static func folded(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "ß", with: "ss").folding(options: .diacriticInsensitive, locale: nil)
    }

    private static let spelledSigns: Set<Substring> = [
        "dot", "at", "dash", "hyphen", "underscore", "slash", "punto", "chiocciola", "trattino", "arroba", "guion", "barra", "point", "arobase",
        "tiret", "punkt", "strich", "bindestrich", "klammeraffe", "schragstrich",
    ]

    private static func letters(of text: String) -> [String] {
        let words = folded(text).split { !$0.isLetter && !$0.isNumber }
        return [words.joined(), words.filter { !spelledSigns.contains($0) }.joined()]
    }
}

private extension StatedFacts.Claim {
    /// Two digits or more that any language writes the same; from ten thousand on some count in other steps.
    var isPlainlyWritten: Bool {
        guard isWritten, fact.kind != .unit else { return fact.kind == .address }
        let digits = fact.text.filter(\.isNumber)
        return digits.count >= 2 && (digits.count <= 4 || digits.hasPrefix("0"))
    }
}

/// Reads one text into claims and readings.
struct FactReader {
    private struct Token {
        enum Kind { case word, digits, sign, address }
        let kind: Kind
        let text: String
        let range: Range<String.Index>
        /// What stands between it and the token before.
        let gap: Substring
    }

    /// Digits that may be a part of a longer number read out in groups.
    private struct Piece {
        let digits: String
        let claim: Int
        let range: Range<String.Index>
    }

    private let text: String
    private let spoken: SpokenNumbers?
    private var language: SpokenNumbers.Language? { spoken?.language }
    private var tokens: [Token] = []
    private var words: [String] = []
    private var pieces: [Piece] = []
    private var hours: Set<Int> = []
    /// A quarter said without its hour, as in "at ten to seven, not at quarter past".
    private var hasLooseQuarter = false
    private(set) var claims: [StatedFacts.Claim] = []
    private(set) var readings: Set<StatedFacts.Reading> = []

    init(text: String, language: SpokenNumbers.Language?) {
        self.text = text
        spoken = language.map { SpokenNumbers(language: $0) }
        tokens = Self.tokens(of: text)
        words = tokens.map(\.text)
    }

    mutating func read() {
        var index = 0
        while index < tokens.count { index += max(1, step(at: index)) }
        if hasLooseQuarter {
            for hour in hours { readings.formUnion([Self.time(hour, 15), Self.time(hour, -15)]) }
        }
        joinPieces()
        loosenRepeats()
        loosenCorrections()
    }

    // MARK: - Tokens

    private static let address = try! NSRegularExpression(
        pattern: #"[\p{L}\p{N}._%+-]+@[\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)+|(?:https?://|www\.)[^\s<>"“”«»]+|(?<![\p{L}\p{N}@.])[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:com|org|net|edu|gov|info|app|dev|io|eu|it|es|fr|de|uk|ch|at|be|nl|us|ai)(?![\p{L}\p{N}])(?:/[^\s<>"“”«»]*)?"#
    )

    private static let dots = "dot|punto|punkt|point"
    private static let ats = "at|chiocciola|arroba|arobase|klammeraffe"
    /// "Anna punto rossi chiocciola example punto com", "example dot com".
    private static let spelledAddress = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}])(?:[\p{L}\p{N}_-]+ (?:(?:"# + dots + #"|underscore|dash|trattino|guion|tiret|minus) [\p{L}\p{N}_-]+ )*(?:"# + ats
            + #") [\p{L}\p{N}-]+(?: (?:"# + dots + #") [\p{L}\p{N}-]+)+|[\p{L}\p{N}-]+ (?:"# + dots + #") (?:com|org|net|eu|io|app))(?![\p{L}\p{N}])"#,
        options: .caseInsensitive
    )

    private static func addresses(in text: String) -> ArraySlice<(range: Range<String.Index>, address: String)> {
        let whole = NSRange(text.startIndex..., in: text)
        let written = address.matches(in: text, range: whole).compactMap { Range($0.range, in: text) }.map { range in
            let address = text[range].reversed().drop { ".,;:!?)…'\"/".contains($0) }.reversed()
            return (range: range.lowerBound..<text.index(range.lowerBound, offsetBy: address.count), address: canonical(String(address)))
        }
        let spelled = spelledAddress.matches(in: text, range: whole).compactMap { Range($0.range, in: text) }.map { (range: $0, address: String(text[$0])) }
        return (written + spelled).sorted { $0.range.lowerBound < $1.range.lowerBound }[...]
    }

    private static func tokens(of text: String) -> [Token] {
        var tokens: [Token] = []
        var end = text.startIndex
        func add(_ kind: Token.Kind, _ range: Range<String.Index>, _ written: String) {
            tokens.append(Token(kind: kind, text: written, range: range, gap: text[end..<range.lowerBound]))
            end = range.upperBound
        }
        var addresses = addresses(in: text)
        var index = text.startIndex
        while index < text.endIndex {
            if let next = addresses.first, next.range.lowerBound <= index {
                addresses.removeFirst()
                guard next.range.lowerBound == index else { continue }
                add(.address, next.range, next.address)
                index = next.range.upperBound
                continue
            }
            let character = text[index]
            if character.isASCII, character.isNumber {
                let stop = endOfDigits(in: text, from: index)
                add(.digits, index..<stop, String(text[index..<stop]))
                index = stop
            } else if character.isLetter {
                var stop = text.index(after: index)
                while stop < text.endIndex, text[stop].isLetter { stop = text.index(after: stop) }
                add(.word, index..<stop, StatedFacts.folded(String(text[index..<stop])))
                index = stop
            } else {
                let next = text.index(after: index)
                if "€$£%".contains(character) { add(.sign, index..<next, String(character)) }
                index = next
            }
        }
        return tokens
    }

    /// Digits with the points, commas, colons, slashes and hyphens between them: 1.250,00, 17:30, 23/3, 07700-900123.
    private static func endOfDigits(in text: String, from start: String.Index) -> String.Index {
        var end = start
        while end < text.endIndex {
            while end < text.endIndex, text[end].isASCII, text[end].isNumber { end = text.index(after: end) }
            guard end < text.endIndex, ".,:/-'’".contains(text[end]) else { break }
            let next = text.index(after: end)
            guard next < text.endIndex, text[next].isASCII, text[next].isNumber else { break }
            end = next
        }
        return end
    }

    private static func canonical(_ address: String) -> String {
        var address = address.lowercased()
        for lead in ["https://", "http://", "www."] where address.hasPrefix(lead) { address.removeFirst(lead.count) }
        return address
    }

    private func joined(_ index: Int) -> Bool {
        tokens.indices.contains(index) && tokens[index].gap.count <= 3 && tokens[index].gap.allSatisfy { $0.isWhitespace && !$0.isNewline || $0 == "-" || $0 == "‑" || $0 == "'" || $0 == "’" }
    }

    private func isWord(_ index: Int, _ options: String...) -> Bool {
        joined(index) && options.contains(words[index])
    }

    // MARK: - One step

    /// Reads what starts at `index` and says how many tokens that took.
    private mutating func step(at index: Int) -> Int {
        let token = tokens[index]
        switch token.kind {
        case .address:
            claim(.address, index..<index + 1, ways: [[.address(token.text)]], isWritten: true)
            return 1
        case .sign:
            unit(token.text, at: index)
            return 1
        case .digits, .word:
            break
        }
        if let used = percent(at: index) {
            claim(.unit, index..<index + used, ways: [[.unit("%")]], isLoose: follows(index) && claims.last?.isLoose == true)
            return used
        }
        if let used = time(at: index) ?? part(at: index) ?? digitTwice(at: index) { return used }
        if token.kind == .digits { return literal(at: index) }
        if let number = number(at: index) { return self.number(number, at: index) }
        if let weekday = spoken?.weekday(token.text) {
            claim(.weekday, index..<index + 1, ways: [[.weekday(weekday)]])
        } else if let month = spoken?.month(token.text) {
            // "May" and "march" are verbs too, and "marzo" is only ever a month.
            let isVerb = language == .en && ["may", "march"].contains(token.text) && !isBesideNumber(index)
            claim(.month, index..<index + 1, ways: [[.month(month)]], isLoose: isVerb)
        } else {
            unit(token.text, at: index)
        }
        return 1
    }

    /// "3 May", "the third of May", "May the third".
    private func isBesideNumber(_ index: Int) -> Bool {
        func isNumber(_ index: Int) -> Bool { tokens.indices.contains(index) && (tokens[index].kind == .digits || spoken?.word(words[index]) != nil) }
        return joined(index) && (isNumber(index - 1) || isWord(index - 1, "of")) || joined(index + 1) && (isNumber(index + 1) || isWord(index + 1, "the") && isNumber(index + 2))
    }

    @discardableResult
    private mutating func claim(
        _ kind: StatedFact.Kind, _ range: Range<Int>, ways: [[StatedFacts.Reading]], also: [StatedFacts.Reading] = [], isLoose: Bool = false,
        isWritten: Bool = false
    ) -> Int {
        let place = tokens[range.lowerBound].range.lowerBound..<tokens[range.upperBound - 1].range.upperBound
        claims.append(.init(fact: StatedFact(kind: kind, text: String(text[place])), range: place, ways: ways, isLoose: isLoose, isWritten: isWritten))
        readings.formUnion(ways.joined())
        readings.formUnion(also)
        return claims.count - 1
    }

    /// Whether the last claim ends right before `index`.
    private func follows(_ index: Int) -> Bool {
        joined(index) && index > 0 && claims.last?.range.upperBound == tokens[index - 1].range.upperBound
    }

    private mutating func unit(_ word: String, at index: Int) {
        guard let unit = SpokenNumbers.unit(word) else { return }
        // "The euro is up": only beside a number does it say what an amount is in.
        let isAmount = follows(index) && claims.last?.isLoose == false
            || joined(index + 1) && (tokens[index + 1].kind == .digits || spoken?.word(words[index + 1]) != nil)
        claim(.unit, index..<index + 1, ways: [[.unit(unit.name)]], isLoose: unit.isLoose || !isAmount)
    }

    /// "per cento" and its likes, where the second word is a number of its own.
    private func percent(at index: Int) -> Int? {
        isWord(index, "per", "por", "pour") && isWord(index + 1, "cent", "cento", "ciento", "cien") ? 2 : nil
    }

    // MARK: - Numbers

    private typealias Number = (value: Double, count: Int, isLoose: Bool)

    /// A whole number in digits or words, with what multiplies it: 7, "twenty-five", "2,5 Millionen", 15k.
    private func number(at index: Int) -> Number? {
        guard let whole = wholeNumber(at: index) else { return nil }
        guard whole.value.isWhole, isWord(index + whole.count, "point", "virgola", "coma", "virgule", "komma") else { return whole }
        // "Two point five", "tre virgola quattordici", "one point two million".
        var decimals = "", next = index + whole.count + 1, step = 1.0
        while step == 1, joined(next), let part = wholeNumber(at: next), part.value.isWhole {
            if tokens[next].kind == .word, let last = spoken?.word(words[next + part.count - 1]), last.isMultiplier { step = last.value }
            guard part.value / step < 100 else { return whole }
            if part.count > 1 || step == 1 { decimals += String(Int(part.value / step)) }
            next += part.count
        }
        guard !decimals.isEmpty, let value = Double("\(Int(whole.value)).\(decimals)") else { return whole }
        return (value * step, next - index, false)
    }

    private func wholeNumber(at index: Int) -> Number? {
        guard index < tokens.count else { return nil }
        if tokens[index].kind == .word { return spoken?.number(in: words, at: index, joined: { joined($0) && tokens[$0].kind == .word }) }
        guard tokens[index].kind == .digits, let value = Double(tokens[index].text.replacingOccurrences(of: ",", with: ".")) else { return nil }
        if index + 1 < tokens.count, joined(index + 1) {
            let next = words[index + 1]
            if let step = Self.steps[next], next.count > 1 || tokens[index + 1].gap.isEmpty { return (value * step, 2, false) }
            if let word = spoken?.word(next), word.isMultiplier, tokens[index + 1].kind == .word { return (value * word.value, 2, false) }
        }
        return (value, 1, value < 2)
    }

    private static let steps: [String: Double] = ["k": 1000, "mln": 1_000_000, "mio": 1_000_000, "mrd": 1_000_000_000, "bn": 1_000_000_000]

    private mutating func number(_ number: Number, at index: Int) -> Int {
        var (value, count, isLoose) = number
        if isHalf(at: index + count, after: value) {
            count += language == .en ? 3 : 2
            value += value >= 1000 ? 500 * (value.truncatingRemainder(dividingBy: 1_000_000) == 0 ? 1000 : 1) : 0.5
            isLoose = false
            if joined(index + count), let word = spoken?.word(words[index + count]), word.isMultiplier {
                count += 1
                value *= word.value
            }
        } else if isLoose, value > 1, followsClockWord(index) || SpokenNumbers.unit(index + count < words.count ? words[index + count] : "") != nil {
            isLoose = false
        }
        var ways = ways(of: value, at: index, count: count)
        // Two weeks, said as fifteen days.
        if value == 15, isWord(index + count, "jours", "dias", "giorni") { ways += [[.number(14)], [.number(2)]] }
        // "Twenty-four seven", "quattro chiacchiere", "due parole".
        if value == 24, language == .en, isWord(index + count, "seven") {
            (count, isLoose) = (count + 1, true)
            ways.append([.number(7)])
        }
        if value < 5, language == .it, isWord(index + count, "chiacchiere", "parole", "passi", "righe") { isLoose = true }
        // "A hundred percent my fault".
        if value == 100, tokens[index].kind == .word, percent(at: index + count) != nil || isWord(index + count, "percent", "prozent") { isLoose = true }
        let id = claim(.number, index..<index + count, ways: ways, isLoose: isLoose)
        if value.isWhole { pieces.append(Piece(digits: String(Int(value)), claim: id, range: claims[id].range)) }
        if value.isWhole { claims[id].digits = String(Int(value)) } else { claims[id].digits = String(value).replacingOccurrences(of: ".", with: language == .en ? "." : ",") }
        amount(value, claim: id, at: index)
        return count
    }

    private func isHalf(at index: Int, after value: Double) -> Bool {
        guard value.isWhole, joined(index), joined(index + 1) else { return false }
        return switch language {
        case .en: words[index] == "and" && words[index + 1] == "a" && isWord(index + 2, "half")
        case .it: words[index] == "e" && ["mezzo", "mezza"].contains(words[index + 1])
        case .es: words[index] == "y" && ["medio", "media"].contains(words[index + 1])
        case .fr: words[index] == "et" && ["demi", "demie"].contains(words[index + 1])
        case .de, nil: false
        }
    }

    /// The number itself, and the hour it may stand for: any up to twelve, a later one only where the words say it is a time.
    private func ways(of value: Double, at index: Int, count: Int) -> [[StatedFacts.Reading]] {
        var ways: [[StatedFacts.Reading]] = [[.number(value)]]
        if value.isWhole, (1...24).contains(value), value <= 12 || followsClockWord(index) || isWord(index + count, "uhr", "h", "heures", "horas", "ore", "hours") {
            ways.append([.time(Int(value) % 12 * 60)])
        }
        // "Nel cinquantadue" is a year.
        if value.isWhole, (10...99).contains(value) { ways += [[.number(1900 + value)], [.number(2000 + value)]] }
        return ways
    }

    private static let clockWords: [SpokenNumbers.Language: Set<String>] = [
        .en: ["at", "by", "from", "until", "till", "to", "before", "after", "around", "about", "past"],
        .it: ["alle", "le", "dalle", "delle", "ore", "all", "l"],
        .es: ["las", "la"],
        .fr: ["a", "vers", "des", "avant", "apres", "jusqu"],
        .de: ["um", "gegen", "ab", "bis", "vor", "nach"],
    ]

    private func followsClockWord(_ index: Int) -> Bool {
        index > 0 && joined(index) && language.flatMap { Self.clockWords[$0] }?.contains(words[index - 1]) == true
    }

    /// "Five euros fifty" and "5.50" are one amount.
    private mutating func amount(_ value: Double, claim id: Int, at index: Int) {
        let links = ["and", "e", "y", "con", "et", "und"]
        guard value.isWhole, (1...99).contains(value), id > 1 else { return }
        let unit = index > 0 && joined(index) && links.contains(words[index - 1]) ? index - 2 : index - 1
        guard unit > 0, SpokenNumbers.unit(words[unit]) != nil, claims[id - 1].fact.kind == .unit, claims[id - 2].fact.kind == .number,
              joined(index), joined(unit), case .number(let whole)? = claims[id - 2].ways.first?.first, whole.isWhole else { return }
        let sum = StatedFacts.Reading.number((whole * 100 + value) / 100)
        claims[id].ways.append([sum])
        claims[id - 2].ways.append([sum])
        readings.insert(sum)
    }

    /// "Double five", in a number read out.
    private mutating func digitTwice(at index: Int) -> Int? {
        guard language == .en else { return nil }
        if ["oh", "o"].contains(words[index]) {
            let follows = index > 0 && joined(index) && pieces.last?.range.upperBound == tokens[index - 1].range.upperBound
            guard follows || joined(index + 1) && spoken?.word(words[index + 1]) != nil else { return nil }
            let id = claim(.number, index..<index + 1, ways: [[.number(0)]], isLoose: true)
            pieces.append(Piece(digits: "0", claim: id, range: claims[id].range))
            return 1
        }
        guard let times = ["double": 2, "triple": 3][words[index]], joined(index + 1), let digit = number(at: index + 1) ?? zero(at: index + 1),
              digit.count == 1, digit.value < 10, digit.value.isWhole else { return nil }
        let id = claim(.number, index..<index + 2, ways: [[.number(digit.value)]], isLoose: true)
        pieces.append(Piece(digits: String(repeating: String(Int(digit.value)), count: times), claim: id, range: claims[id].range))
        return 2
    }

    private func zero(at index: Int) -> Number? { ["oh", "o"].contains(words[index]) ? (0, 1, true) : nil }

    // MARK: - Digits

    private mutating func literal(at index: Int) -> Int {
        let written = tokens[index].text
        if written.allSatisfy(\.isNumber), let value = Double(written), isHalf(at: index + 1, after: value) { return number((value, 1, false), at: index) }
        if written.allSatisfy(\.isNumber) || written.wholeMatch(of: /[0-9]+[.,][0-9]{1,2}/) != nil, let number = number(at: index), number.count == 2 {
            let id = claim(.number, index..<index + 2, ways: [[.number(number.value)]], isWritten: true)
            pieces.append(Piece(digits: String(Int(number.value)), claim: id, range: claims[id].range))
            return 2
        }
        let isListMark = isListMark(index)
        for part in Self.parts(of: written) {
            let first = claims.count
            read(part, at: index)
            for id in first..<claims.count where isListMark { claims[id].isLoose = true }
        }
        return 1
    }

    /// Cut at the hyphens and slashes that don't make a date.
    private static func parts(of written: String) -> [String] {
        let fields = written.split { "/-".contains($0) }.map(String.init)
        let isDate = fields.count == 3 && Set(written.filter { "/-".contains($0) }).count == 1 && dateParts(fields) != nil
        return isDate ? [written] : fields
    }

    private static func dateParts(_ fields: [String]) -> (days: [Int], year: Int)? {
        let numbers = fields.compactMap { Int($0) }
        guard fields.count == 3, numbers.count == 3 else { return nil }
        let isFirst = fields[0].count == 4
        guard isFirst || fields[2].count == 4 || fields[2].count == 2 else { return nil }
        let days = isFirst ? Array(numbers[1...]) : Array(numbers[..<2]), year = isFirst ? numbers[0] : numbers[2]
        guard days.allSatisfy({ (1...31).contains($0) }), days.min()! <= 12, fields.allSatisfy({ $0.count <= 2 || $0.count == 4 }) else { return nil }
        return (days, year)
    }

    private mutating func read(_ written: String, at index: Int) {
        let fields = written.split { !$0.isNumber }.map(String.init)
        let signs = written.filter { !$0.isNumber }
        let place = index..<index + 1
        func add(_ kind: StatedFact.Kind, _ ways: [[StatedFacts.Reading]], digits: String?, isLoose: Bool = false) {
            let id = claim(kind, place, ways: ways, isLoose: isLoose, isWritten: true)
            if let digits { pieces.append(Piece(digits: digits, claim: id, range: claims[id].range)) }
        }
        if let date = Self.dateParts(fields), Set(signs).count == 1, signs.first != ":" {
            for day in date.days { add(.number, [[.number(Double(day))]] + (day <= 12 ? [[.month(day)]] : []), digits: nil) }
            add(.number, [[.number(Double(date.year))]] + (date.year < 100 ? [[.number(Double(2000 + date.year))]] : []), digits: nil)
            if date.year < 100 { readings.insert(.number(Double(2000 + date.year))) } else { readings.insert(.number(Double(date.year % 100))) }
            return
        }
        if signs.first == ":", let hour = Int(fields[0]), let minute = Int(fields[1]), hour <= 24, minute < 60 {
            hours.insert(hour % 12)
            let id = claim(.time, place, ways: [[Self.time(hour, minute)]], isWritten: true)
            // Some languages write the hour and the minutes apart.
            claims[id].ways.append([.number(Double(hour)), .number(Double(minute))])
            return
        }
        if fields.count == 1 {
            guard let value = Double(written) else { return }
            var ways = ways(of: value, at: index, count: 1)
            // A day beside a slash may be a month: 23/3.
            if tokens[index].text.contains("/"), (1...12).contains(value) { ways.append([.month(Int(value))]) }
            add(.number, ways, digits: written, isLoose: value < 2)
            amount(value, claim: claims.count - 1, at: index)
            return
        }
        let isGrouped = fields[0].count <= 3 && fields[0] != "0" && fields.dropFirst().allSatisfy { $0.count == 3 }
        if isGrouped, Set(signs).count == 1 {
            let whole = Double(fields.joined()) ?? 0
            let decimal = fields.count == 2 && signs != "'" && signs != "’" ? Double(fields.joined(separator: ".")) : nil
            add(.number, [[.number(whole)]] + (decimal.map { [[.number($0)]] } ?? []), digits: fields.joined())
            return
        }
        if fields.count >= 2, fields.dropFirst().dropLast().allSatisfy({ $0.count == 3 }), fields.count == 2 || signs.last != signs.first,
           let value = Double(fields.dropLast().joined() + "." + fields.last!) {
            var ways: [[StatedFacts.Reading]] = [[.number(value)]]
            if signs == ".", let hour = Int(fields[0]), let minute = Int(fields[1]) {
                if fields[1].count == 2, hour <= 24, minute < 60 { ways.append([Self.time(hour, minute)]) }
                if (1...31).contains(hour), (1...12).contains(minute) { ways.append([.number(Double(hour)), .month(minute)]) }
            }
            add(.number, ways, digits: nil)
            return
        }
        for field in fields { add(.number, [[.number(Double(field) ?? 0)]], digits: field) }
    }

    private static func time(_ hour: Int, _ minute: Int) -> StatedFacts.Reading { .time(((hour * 60 + minute) % 720 + 720) % 720) }

    /// "1." or "2)" at the start of a line.
    private func isListMark(_ index: Int) -> Bool {
        let range = tokens[index].range
        let line = text[..<range.lowerBound].reversed().prefix { !$0.isNewline }
        guard line.allSatisfy({ $0.isWhitespace || "#*-•".contains($0) }), range.upperBound < text.endIndex, ".)".contains(text[range.upperBound]) else { return false }
        let after = text.index(after: range.upperBound)
        return after < text.endIndex && text[after].isWhitespace
    }

    // MARK: - Times

    private struct Clock {
        var hour: Int
        var minute: Int
        var count: Int
        /// The numbers in it, when the same words could be two numbers: "ten to eight", "dieci e venti".
        var parts: [String] = []
        /// Whether it can only be a time, as "from ten to eight" isn't.
        var isCertain = true
    }

    private mutating func time(at index: Int) -> Int? {
        guard let clock = clock(at: index) else { return nil }
        let length = Double(clock.hour * 60 + clock.minute)
        var ways: [[StatedFacts.Reading]] = [[Self.time(clock.hour, clock.minute)]]
        if !clock.parts.isEmpty { ways.append(clock.parts.map { .number(Double($0) ?? 0) }) }
        // "Due ore e mezza" is two and a half, or a hundred and fifty minutes.
        if clock.minute == 30 { ways += [[.number(length / 60)], [.number(length)]] }
        let id = claim(.time, index..<index + clock.count, ways: ways, also: length > 60 ? [.number(length)] : [])
        if clock.isCertain || index > 0 && Self.atWords.contains(words[index - 1]) {
            let hour = clock.minute < 0 ? (clock.hour + 23) % 24 : clock.hour, minute = (clock.minute + 60) % 60
            claims[id].digits = "\(hour):\(minute < 10 ? "0" : "")\(minute)"
        }
        for part in clock.parts { pieces.append(Piece(digits: part, claim: id, range: claims[id].range)) }
        hours.insert(((clock.hour + (clock.minute < 0 ? -1 : 0)) % 12 + 12) % 12)
        hours.insert(clock.hour % 12)
        return clock.count
    }

    /// After these two numbers are a time.
    private static let atWords: Set<String> = ["at", "alle", "le", "las", "a", "um"]

    /// An hour, with the word for it when one follows: "sette", "sept heures", "mezzogiorno".
    private func hour(at index: Int, opens: Bool = false) -> (value: Int, count: Int, saysHour: Bool)? {
        guard opens || joined(index) else { return nil }
        if let name = Self.namedHours[words[index]], index == 0 || words[index - 1] != "apres" { return (name, 1, true) }
        guard let number = number(at: index), number.value.isWhole, (0...24).contains(number.value),
              language != .en || !number.isLoose || number.value < 2, tokens[index].text.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        let next = index + number.count
        let says = isWord(next, "ora", "ore", "hora", "horas", "heure", "heures", "h", "uhr") || (language == .en && isWord(next, "hour", "hours"))
        return (Int(number.value), number.count + (says ? 1 : 0), says)
    }

    private static let namedHours: [String: Int] = [
        "noon": 12, "midday": 12, "midnight": 0, "mezzogiorno": 12, "mezzanotte": 0, "mediodia": 12, "medianoche": 0, "midi": 12, "minuit": 0,
        "mitternacht": 0,
    ]

    private func minutes(at index: Int) -> (value: Int, count: Int)? {
        guard joined(index), let number = number(at: index), number.value.isWhole, !number.isLoose || number.value == 1, (1...59).contains(number.value),
              tokens[index].text.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return (Int(number.value), number.count)
    }

    private func clock(at index: Int) -> Clock? {
        let phrase: Clock? = switch language {
        case .en: english(at: index)
        case .de: german(at: index)
        case .it: added(at: index, and: "e", less: "meno", half: ["mezza", "mezzo"], quarter: ["quarto"], articles: ["un"]) ?? before(at: index, words: ["alle", "all"])
        case .es: added(at: index, and: "y", less: "menos", half: ["media"], quarter: ["cuarto"], articles: ["un"]) ?? before(at: index, words: ["para"])
        case .fr: added(at: index, and: "et", less: "moins", half: ["demi", "demie"], quarter: ["quart"], articles: ["un", "le"])
        case nil: nil
        }
        if let phrase { return phrase }
        guard let hour = hour(at: index, opens: true) else { return nil }
        let next = index + hour.count
        if language == .en, isWord(next, "o"), isWord(next + 1, "clock") { return Clock(hour: hour.value, minute: 0, count: hour.count + 2) }
        // "Seven thirty", "17 h 30", "siebzehn Uhr dreißig".
        let isNamed = Self.namedHours[words[index]] != nil
        if let minute = minutes(at: next), minute.value >= 10 || hour.saysHour, !isNamed,
           hour.saysHour || tokens[index].kind == .word || tokens[next].kind == .word || tokens[next].text.count == 2 {
            return Clock(
                hour: hour.value, minute: minute.value, count: hour.count + minute.count,
                parts: hour.saysHour && words[index + hour.count - 1] == "uhr" ? [] : [digits(at: index, hour.value), digits(at: next, minute.value)], isCertain: hour.saysHour
            )
        }
        if hour.saysHour { return Clock(hour: hour.value, minute: 0, count: hour.count, parts: isNamed ? [] : [digits(at: index, hour.value)]) }
        return nil
    }

    private func digits(at index: Int, _ value: Int) -> String { tokens[index].kind == .digits ? tokens[index].text : String(value) }

    private func english(at index: Int) -> Clock? {
        let past = ["past", "after"], to = ["to", "till", "til", "of", "before"]
        func side(_ next: Int, _ minute: Int, parts: Bool) -> Clock? {
            guard joined(next), past.contains(words[next]) || to.contains(words[next]), let hour = hour(at: next + 1) else { return nil }
            let isPast = past.contains(words[next])
            return Clock(
                hour: hour.value, minute: isPast ? minute : -minute, count: next + 1 + hour.count - index,
                parts: parts ? [String(minute), String(hour.value)] : [], isCertain: !parts
            )
        }
        switch words[index] {
        case "half":
            if let clock = side(index + 1, 30, parts: false) { return clock }
            guard let hour = hour(at: index + 1), (1...12).contains(hour.value), !hour.saysHour else { return nil }
            return Clock(hour: hour.value, minute: 30, count: 1 + hour.count, parts: [])
        case "quarter":
            return side(index + 1, 15, parts: false)
        default:
            guard index == 0 || tokens[index].kind != .address, let minute = number(at: index), minute.value.isWhole, (1...29).contains(minute.value) else { return nil }
            let next = index + minute.count
            return side(isWord(next, "minutes", "minute") ? next + 1 : next, Int(minute.value), parts: true)
        }
    }

    private func german(at index: Int) -> Clock? {
        func hourAfter(_ next: Int) -> (value: Int, count: Int)? { hour(at: next).map { ($0.value, $0.count) } }
        func side(_ next: Int, _ minute: Int, parts: Bool) -> Clock? {
            guard isWord(next, "nach", "vor") else { return nil }
            let signed = words[next] == "nach" ? minute : -minute
            if isWord(next + 1, "halb"), let hour = hourAfter(next + 2) {
                return Clock(hour: hour.value - 1, minute: 30 + signed, count: next + 2 + hour.count - index)
            }
            guard let hour = hourAfter(next + 1) else { return nil }
            return Clock(hour: hour.value, minute: signed, count: next + 1 + hour.count - index, parts: parts ? [String(minute), String(hour.value)] : [], isCertain: !parts)
        }
        switch words[index] {
        case "halb": return hourAfter(index + 1).map { Clock(hour: $0.value - 1, minute: 30, count: 1 + $0.count) }
        case "viertel":
            return side(index + 1, 15, parts: false) ?? hourAfter(index + 1).map { Clock(hour: $0.value - 1, minute: 15, count: 1 + $0.count) }
        case "viertelstunde": return side(index + 1, 15, parts: false)
        case "dreiviertel": return hourAfter(index + 1).map { Clock(hour: $0.value - 1, minute: 45, count: 1 + $0.count) }
        case "drei" where isWord(index + 1, "viertel"):
            return hourAfter(index + 2).map { Clock(hour: $0.value - 1, minute: 45, count: 2 + $0.count) }
        default:
            guard let minute = number(at: index), minute.value.isWhole, (1...29).contains(minute.value) else { return nil }
            let next = index + minute.count
            return side(isWord(next, "minuten", "minute") ? next + 1 : next, Int(minute.value), parts: true)
        }
    }

    /// "Le cinque e mezza", "las diez menos cuarto", "sept heures moins le quart".
    private func added(at index: Int, and: String, less: String, half: [String], quarter: [String], articles: [String]) -> Clock? {
        guard let hour = hour(at: index, opens: true) else { return nil }
        let link = index + hour.count
        guard isWord(link, and, less) else { return nil }
        let isLess = words[link] == less
        var next = link + 1
        func clock(_ minute: Int, _ used: Int, parts: Bool = false) -> Clock {
            Clock(
                hour: hour.value, minute: isLess ? -minute : minute, count: next + used - index,
                parts: parts ? [String(hour.value), String(minute)] : [], isCertain: isLess || !parts || hour.saysHour
            )
        }
        guard joined(next) else { return nil }
        if !isLess, half.contains(words[next]) { return clock(30, 1) }
        if ["tre", "tres", "trois"].contains(words[next]), joined(next + 1), ["quarti", "cuartos", "quarts"].contains(words[next + 1]) { return clock(45, 2) }
        if articles.contains(words[next]), joined(next + 1), quarter.contains(words[next + 1]) { next += 1 }
        if quarter.contains(words[next]) { return clock(15, 1) }
        return minutes(at: next).map { clock($0.value, $0.count, parts: true) }
    }

    /// "Un quarto alle otto", "diez para las ocho".
    private func before(at index: Int, words links: [String]) -> Clock? {
        let isQuarter = ["quarto", "cuarto"].contains(words[index])
        guard let minute = isQuarter ? (15, 1) : minutes(at: index), minute.value < 30 else { return nil }
        var next = index + minute.count
        guard joined(next), links.contains(words[next]) else { return nil }
        next += isWord(next + 1, "las", "la") ? 2 : 1
        guard let hour = hour(at: next) else { return nil }
        return Clock(hour: hour.value, minute: -minute.value, count: next + hour.count - index, parts: isQuarter ? [] : [String(minute.value), String(hour.value)], isCertain: isQuarter)
    }

    /// Halves, thirds and quarters, of an hour or of anything: they match the minutes, the share or the number, and are never missed.
    private mutating func part(at index: Int) -> Int? {
        let nouns: Set = ["hour", "ora", "hora", "heure", "stunde"]
        func isPartOfHour(within limit: Int) -> Bool {
            (index + 1...index + limit).contains { joined($0) && nouns.contains(words[$0]) }
        }
        func loose(_ values: [Double]) -> Int {
            claim(.number, index..<index + 1, ways: values.map { [.number($0)] }, also: [.unit("%")], isLoose: true)
            return 1
        }
        switch words[index] {
        case "half", "mezz", "mezza", "mezzo", "media", "medio", "demi", "demie", "halb", "halbe", "halben", "halbes":
            if isPartOfHour(within: 2) { return loose([30, 0.5]) }
            for next in index + 1...index + 2 where joined(next) {
                if let word = spoken?.word(words[next]), word.value >= 10 { return loose([word.value / 2]) + next - index }
            }
            // "Two days and a half", "kilo y medio".
            var values = [0.5, 1.5, 50]
            if let last = claims.indices.last(where: { !claims[$0].isLoose }), claims[last].fact.kind == .number, case .number(let value)? = claims[last].ways.first?.first, value.isWhole,
               text[claims[last].range.upperBound..<tokens[index].range.lowerBound].count <= 24 {
                claims[last].ways.append([.number(value + 0.5)])
                values.append(value + 0.5)
            }
            return loose(values)
        case "viertelstunde": return loose([15])
        case "dreiviertelstunde": return loose([45])
        case "hour": return isHalf(at: index + 1, after: 1) ? loose([1.5, 90, 30]) + 3 : loose([1])
        default:
            guard let share = spoken?.share(words[index]) else { return nil }
            if share == 4 { hasLooseQuarter = true }
            return loose([share, 1, (100 / share).rounded(), 100 / share, (200 / share).rounded(), 75] + (share == 4 && isPartOfHour(within: 3) ? [15, 45] : []))
        }
    }

    // MARK: - After reading

    /// Digits read out in groups are one number, however the other text groups them.
    private mutating func joinPieces() {
        func continues(_ index: Int) -> Bool {
            let gap = text[pieces[index - 1].range.upperBound..<max(pieces[index].range.lowerBound, pieces[index - 1].range.upperBound)]
            return gap.count <= 3 && gap.allSatisfy { $0.isWhitespace || ".,-–/()".contains($0) }
        }
        var start = 0, opening = 0
        while start < pieces.count {
            if start == 0 || !continues(start) { opening = start }
            var digits = ""
            for end in start..<min(pieces.count, start + 24) {
                guard end == start || continues(end) else { break }
                digits += pieces[end].digits
                guard (3...24).contains(digits.count) else { continue }
                readings.insert(.digits(digits))
                for id in Set(pieces[start...end].map(\.claim)) { claims[id].ways.append([.digits(digits)]) }
            }
            // The whole number is what was lost, not a group of it.
            if start + 1 == pieces.count || !continues(start + 1), start > opening {
                let whole = String(text[pieces[opening].range.lowerBound..<pieces[start].range.upperBound])
                for id in Set(pieces[opening...start].map(\.claim)) { claims[id].fact = StatedFact(kind: claims[id].fact.kind, text: whole) }
            }
            start += 1
        }
    }

    /// "At five, at five thirty": the first five is a start the speaker said again.
    private mutating func loosenRepeats() {
        for id in claims.indices where claims[id].fact.kind == .number {
            if case .number(let value)? = claims[id].ways.first?.first, value.isWhole, (1...24).contains(value), hours.contains(Int(value) % 12) {
                claims[id].isLoose = true
            }
        }
    }

    private static let corrections = try! NSRegularExpression(
        pattern: #"(?<!\p{L})(?:no,? wait|wait,? no|sorry|i mean|i meant|scratch that|actually|or rather|make that|anzi|scusa|scusami|volevo dire|cioè|mi correggo|o meglio|no,? aspetta|perdón|digo|quiero decir|mejor dicho|corrijo|no,? espera|pardon|je veux dire|enfin|plutôt|non,? attends|je me trompe|quatsch|ich meine|entschuldigung|besser gesagt|beziehungsweise|vielmehr|moment)(?!\p{L})|[,.…–-]\s*(?:äh,?\s*|uh,?\s*|eh,?\s*|euh,?\s*)?(?:no|non|nein)\s*[,.…–-]"#,
        options: .caseInsensitive
    )

    /// "At five, no, sorry, at six": a clean-up rightly drops the five.
    private mutating func loosenCorrections() {
        for match in Self.corrections.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let cue = Range(match.range, in: text) else { continue }
            for id in claims.indices where claims[id].range.upperBound <= cue.lowerBound {
                if text.distance(from: claims[id].range.upperBound, to: cue.lowerBound) <= 60 { claims[id].isLoose = true }
            }
        }
    }
}

private extension Double {
    var isWhole: Bool { self == rounded() && abs(self) < 1e15 }
}
