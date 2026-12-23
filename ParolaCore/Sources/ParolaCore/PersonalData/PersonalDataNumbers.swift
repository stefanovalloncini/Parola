import Foundation

/// Finds the numbers that say who someone is: phones, payment cards, IBANs and tax or identity numbers. Digits read out in
/// groups or one by one, with spaces, dots, dashes, pauses or a line break between them, are one number.
struct PersonalDataNumbers {
    /// The text without its asides, every other character where it was.
    let text: PersonalDataText
    private let asides: [Range<Int>]

    init(text: PersonalDataText) {
        asides = Self.asides(in: text)
        guard !asides.isEmpty else {
            self.text = text
            return
        }
        let blanked = NSMutableString(string: text.string)
        for aside in asides {
            blanked.replaceCharacters(in: NSRange(aside), with: String(repeating: Self.blank, count: aside.count))
        }
        self.text = PersonalDataText(blanked as String)
    }

    func matches() -> [PersonalDataMatch] {
        let codes = ibans() + fiscalCodes() + corsicanNumbers()
        return (codes + runs(outside: codes.map(\.range)).flatMap { matches(in: $0) }).flatMap(parts(of:))
    }

    // MARK: - What the other person says meanwhile

    /// A line separator: white space to every pattern, and in no transcript.
    private static let blank: Character = "\u{2028}"
    private static let line = PersonalDataPattern(#"[^\n]+"#)
    private static let digit = PersonalDataPattern(#"\p{Nd}"#)
    private static let word = PersonalDataPattern(#"\p{L}[\p{L}'’\-]*"#)

    /// The lines of a few words between two lines with digits, such as the "Ok." of whoever writes the number down.
    private static func asides(in text: PersonalDataText) -> [Range<Int>] {
        guard text.string.utf8.contains(UInt8(ascii: "\n")) else { return [] }
        var asides: [Range<Int>] = []
        var waiting: [Range<Int>] = []
        var followsDigits = false
        for range in line.ranges(in: text) {
            let said = text.substring(range)
            guard range.count <= 24, !digit.isFound(in: said) else {
                let hasDigits = digit.isFound(in: said) || groupPattern.isFound(in: said)
                if hasDigits, followsDigits { asides += waiting }
                waiting = []
                followsDigits = hasDigits
                continue
            }
            let words = word.ranges(in: PersonalDataText(said)).map { PersonalDataText(said).substring($0).lowercased() }
            if !words.isEmpty, words.allSatisfy({ digitWords[$0] != nil }) {
                if followsDigits { asides += waiting }
                waiting = []
                followsDigits = true
            } else if words.count <= 4, waiting.count < 3 {
                waiting.append(range)
            } else {
                waiting = []
                followsDigits = groupPattern.isFound(in: said)
            }
        }
        return asides
    }

    /// A number read out around an aside, without the aside.
    private func parts(of match: PersonalDataMatch) -> [PersonalDataMatch] {
        let inside = asides.filter { $0.overlaps(match.range) }
        guard !inside.isEmpty else { return [match] }
        var parts: [PersonalDataMatch] = []
        var start = match.range.lowerBound
        for end in inside.map(\.lowerBound) + [match.range.upperBound] {
            let said = text.substring(start..<max(start, end))
            let takesUp = parts.isEmpty ? nil : Self.takingUpAtStart.ranges(in: PersonalDataText(said)).first
            let lead = takesUp?.upperBound ?? said.prefix(while: \.isWhitespace).utf16.count, trail = String(said.reversed().prefix(while: \.isWhitespace)).utf16.count
            if lead + trail < said.utf16.count {
                parts.append(PersonalDataMatch(range: (start + lead)..<(end - trail), kind: match.kind, key: match.key, continues: !parts.isEmpty))
            }
            start = inside.first { $0.lowerBound == end }?.upperBound ?? end
        }
        return parts
    }

    /// The numbers `known` recognizes by their digits, whatever the words around them say.
    func matches(known: (_ digits: String) -> PersonalDataMatch?) -> [PersonalDataMatch] {
        runs(outside: []).flatMap { run in
            matches(in: run) { window in
                known(window.digits).map { PersonalDataMatch(range: window.start..<window.end, kind: $0.kind, key: $0.key) }
            }
        }.flatMap(parts(of:))
    }

    /// Nine digits tell two phone numbers apart and leave out what is dialled only from another country.
    static func phoneKey(of digits: String) -> String { String(digits.drop { $0 == "0" }.suffix(9)) }

    // MARK: - Digits in groups

    struct Group {
        var range: Range<Int>
        var digits: String
        /// A digit said as a word, as in "three".
        var isWord: Bool
        /// A letter touches it on that side, as in "A4" or "3rd".
        var touchesBefore: Bool
        var touchesAfter: Bool
    }

    struct Run {
        var groups: [Group]
        /// What stands before each group but the first.
        var gaps: [String]
        /// A plus sign, or the word for one, stands before the first group.
        var hasPlus: Bool
        /// Where that sign starts, or the first group.
        var start: Int
    }

    private static let digitWords: [String: String] = [
        "zero": "0", "oh": "0", "cero": "0", "zéro": "0", "null": "0",
        "one": "1", "uno": "1", "un": "1", "eins": "1",
        "two": "2", "due": "2", "dos": "2", "deux": "2", "zwei": "2", "zwo": "2",
        "three": "3", "tre": "3", "tres": "3", "trois": "3", "drei": "3",
        "four": "4", "quattro": "4", "cuatro": "4", "quatre": "4", "vier": "4",
        "five": "5", "cinque": "5", "cinco": "5", "cinq": "5", "fünf": "5",
        "six": "6", "sei": "6", "seis": "6", "sechs": "6",
        "seven": "7", "sette": "7", "siete": "7", "sept": "7", "sieben": "7",
        "eight": "8", "otto": "8", "ocho": "8", "huit": "8", "acht": "8",
        "nine": "9", "nove": "9", "nueve": "9", "neuf": "9", "neun": "9",
    ]

    private static let groupPattern: PersonalDataPattern = {
        let words = digitWords.keys.sorted { $0.count > $1.count }.joined(separator: "|")
        return PersonalDataPattern(
            #"\p{Nd}+|(?<![\p{L}\p{N}])(?:"# + words + #")(?![\p{L}\p{N}])"#
                + #"|(?<![\p{L}\p{N}])(?:"# + repeats.keys.joined(separator: "|") + #")[\s\-]+(?:\p{Nd}|"# + words + #")(?![\p{L}\p{N}])"#
        )
    }()
    /// "Double oh", "doppio zero".
    private static let repeats = ["double": 2, "triple": 3, "doppio": 2, "doppia": 2, "triplo": 3, "doble": 2, "doppel": 2, "doppelt": 2]
    /// What a pause between two groups can be: spaces, light punctuation, a hesitation.
    private static let gapPattern = PersonalDataPattern(
        #"^(?:[\s.,\-–—/()…·]*(?:(?:uh|uhm|erm|ehm|eh|ähm|äh|euh|hmm|mmm|mh)[\s.,\-–—…]+)?|\s?[,…]\s?um[,…]\s?)$"#
    )
    private static let plusPattern = PersonalDataPattern(#"(?:\+|(?<![\p{L}\p{N}])(?:plus|più|más)\s)[\s(]{0,2}$"#)

    /// What stands between two groups, without an aside and the "and then" that takes the number up again after it.
    private func pause(_ range: Range<Int>) -> String {
        let written = text.substring(range)
        guard written.contains(Self.blank) else { return written }
        let gap = written.filter { $0 != Self.blank }
        return Self.takingUp.lastStart(in: gap).map { String(gap.utf16.prefix($0)) ?? gap } ?? gap
    }

    private func pauseLength(_ range: Range<Int>) -> Int {
        guard range.count > 14, range.count <= 80 else { return range.count }
        return asides.reduce(range.count) { $1.overlaps(range) ? $0 - $1.count : $0 }
    }

    private static let takingUpWords = #"(?:(?:e|poi|and|then|y|luego|et|puis|und|dann)[\s,]+)+"#
    private static let takingUp = PersonalDataPattern(#"(?<!\p{L})"# + takingUpWords + "$")
    private static let takingUpAtStart = PersonalDataPattern(#"^\s*"# + takingUpWords)

    private func runs(outside codes: [Range<Int>]) -> [Run] {
        var runs: [Run] = []
        var last: Group?
        for match in Self.groupPattern.matches(in: text) {
            guard let range = Range(match.range), !codes.contains(where: { $0.overlaps(range) }) else {
                last = nil
                continue
            }
            let written = text.substring(range)
            let word = Self.spoken(written)
            let group = Group(
                range: range, digits: word ?? Self.digits(of: written), isWord: word != nil,
                touchesBefore: text.before(range.lowerBound, 1).contains(where: \.isLetter),
                touchesAfter: text.after(range.upperBound, 1).contains(where: \.isLetter)
            )
            if let before = last, !runs.isEmpty, !before.touchesAfter, !group.touchesBefore,
               pauseLength(before.range.upperBound..<range.lowerBound) <= 14 {
                let gap = pause(before.range.upperBound..<range.lowerBound)
                if gap.contains("+") == false, Self.gapPattern.isFound(in: gap) {
                    runs[runs.count - 1].groups.append(group)
                    runs[runs.count - 1].gaps.append(gap)
                    last = group
                    continue
                }
            }
            let lead = text.before(range.lowerBound, 8)
            let plus = Self.plusPattern.lastStart(in: lead)
            runs.append(Run(
                groups: [group], gaps: [], hasPlus: plus != nil,
                start: plus.map { range.lowerBound - lead.utf16.count + $0 } ?? range.lowerBound
            ))
            last = group
        }
        return runs
    }

    /// The digits a word stands for, twice over in "double seven"; nil for digits written as such.
    private static func spoken(_ written: String) -> String? {
        let words = written.lowercased().split { $0.isWhitespace || $0 == "-" }.map(String.init)
        guard let last = words.last, let digit = digitWords[last] ?? (words.count > 1 ? digits(of: last) : nil) else { return nil }
        return String(repeating: digit, count: words.count > 1 ? repeats[words[0]] ?? 1 : 1)
    }

    private static func digits(of written: String) -> String {
        written.compactMap { $0.wholeNumberValue.map(String.init) }.joined()
    }

    // MARK: - What a run holds

    private static let longestNumber = 19

    /// The numbers of a run: at each group, one a check digit proves, or else the longest that reads as a phone's, or else any that the words
    /// before it call one.
    private func matches(in run: Run) -> [PersonalDataMatch] {
        matches(in: run, tries: [{ $0.proved() }, { $0.phone() }, { $0.announcedPhone() }])
    }

    private func matches(in run: Run, _ read: (Window) -> PersonalDataMatch?) -> [PersonalDataMatch] {
        withoutActuallyEscaping(read) { matches(in: run, tries: [$0]) }
    }

    private func matches(in run: Run, tries: [(Window) -> PersonalDataMatch?]) -> [PersonalDataMatch] {
        var found: [PersonalDataMatch] = []
        var first = 0
        while first < run.groups.count {
            guard let hit = number(among: windows(of: run, from: first), tries: tries) else {
                first += 1
                continue
            }
            found.append(hit.match)
            first = hit.next
        }
        return found
    }

    private func number(among windows: [Window], tries: [(Window) -> PersonalDataMatch?]) -> (match: PersonalDataMatch, next: Int)? {
        for read in tries {
            for window in windows {
                if let match = read(window) { return (match, window.groups.upperBound) }
            }
        }
        return nil
    }

    /// The groups from `first` on read as one number, the longest first.
    private func windows(of run: Run, from first: Int) -> [Window] {
        var windows: [Window] = []
        var digits = ""
        for last in first..<run.groups.count {
            digits += run.groups[last].digits
            guard digits.count <= Self.longestNumber else { break }
            windows.append(Window(run: run, groups: first..<(last + 1), digits: digits, text: text))
        }
        return windows.reversed()
    }

    // MARK: - Codes of letters and digits

    private static let ibanLengths: [String: Int] = [
        "AD": 24, "AT": 20, "BE": 16, "BG": 22, "CH": 21, "CY": 28, "CZ": 24, "DE": 22, "DK": 18, "EE": 20, "ES": 24, "FI": 18, "FO": 18,
        "FR": 27, "GB": 22, "GI": 23, "GR": 27, "HR": 21, "HU": 28, "IE": 22, "IS": 26, "IT": 27, "LI": 21, "LT": 20, "LU": 20, "LV": 21,
        "MC": 27, "MT": 31, "NL": 18, "NO": 15, "PL": 28, "PT": 25, "RO": 24, "RS": 22, "SE": 24, "SI": 19, "SK": 24, "SM": 27, "TR": 26,
        "UA": 29, "VA": 22, "AE": 23, "AL": 28, "BA": 20, "BR": 29, "IL": 23, "MD": 24, "ME": 22, "MK": 19, "QA": 29, "SA": 24, "TN": 24,
    ]
    private static let ibanStart = PersonalDataPattern(
        #"(?<![\p{L}\p{N}])([A-Za-z])[\s.\-]{0,2}([A-Za-z])[\s.,\-]{0,2}(\d)[\s.,\-]{0,2}(\d)"#
    )

    private func ibans() -> [PersonalDataMatch] {
        var found: [PersonalDataMatch] = []
        for match in Self.ibanStart.matches(in: text) {
            guard let whole = Range(match.range), let one = Range(match.range(at: 1)), let two = Range(match.range(at: 2)) else { continue }
            let country = text.substring(one) + text.substring(two)
            guard let length = Self.ibanLengths[country.uppercased()],
                  let code = gathered(from: whole.lowerBound, count: length, widestGap: 3) else { continue }
            let isUpper = !code.characters.contains(where: \.isLowercase)
            let digitCount = code.characters.count(where: \.isNumber)
            // One misheard digit breaks the check, and the rest is still someone's account.
            let reads = isUpper && digitCount * 10 >= length * 6 && code.endsWhole
            guard PersonalDataChecks.iban(code.characters.uppercased()) || reads else { continue }
            found.append(PersonalDataMatch(range: code.range, kind: .iban, key: code.characters.uppercased()))
        }
        return found
    }

    /// `count` letters and digits from `start`, across gaps of light punctuation; nil when the text runs into something else first.
    private func gathered(from start: Int, count: Int, widestGap: Int) -> (range: Range<Int>, characters: String, endsWhole: Bool)? {
        let ahead = text.after(start, count * (widestGap + 1) + asides.reduce(0) { $0 + $1.count })
        var characters = ""
        var end = start
        var offset = start
        var gap = 0
        var endsWhole = true
        for character in ahead {
            let isPart = character.isASCII && (character.isLetter || character.isNumber)
            if characters.count == count {
                endsWhole = !(character.isLetter || character.isNumber)
                break
            }
            if isPart {
                characters.append(character)
                gap = 0
                end = offset + character.utf16.count
            } else if character != Self.blank {
                gap += 1
                guard gap <= widestGap, character.isWhitespace || ".,-–—/".contains(character) else { return nil }
            }
            offset += character.utf16.count
        }
        guard characters.count == count else { return nil }
        return (start..<end, characters, endsWhole)
    }

    /// Italy's codice fiscale: six letters, two digits, a letter, two digits, a letter, three digits and a check letter. A letter can
    /// stand for a digit where two people would share a code.
    private static let fiscalCode: PersonalDataPattern = {
        let gap = #"[\s.,\-]{0,3}(?:\x{2028}+\s)?"#
        let digit = "[0-9LMNPQRSTUV]"
        let places = Array(repeating: "[A-Z]", count: 6) + [digit, digit, "[ABCDEHLMPRST]", digit, digit, "[A-Z]", digit, digit, digit, "[A-Z]"]
        return PersonalDataPattern(#"(?<![\p{L}\p{N}])"# + places.joined(separator: gap) + #"(?![\p{L}\p{N}])"#)
    }()

    private func fiscalCodes() -> [PersonalDataMatch] {
        Self.fiscalCode.ranges(in: text).compactMap { range in
            let written = text.substring(range)
            let code = written.filter { $0.isLetter || $0.isNumber }
            guard code.count(where: \.isNumber) >= 4 else { return nil }
            let proved = PersonalDataChecks.fiscalCode(code.uppercased())
            // The shape alone is this code's and no other's; a misheard letter leaves it as telling as before.
            guard proved || (code == code.uppercased() && code.count(where: \.isNumber) >= 6) else { return nil }
            return PersonalDataMatch(range: range, kind: .idNumber, key: code.uppercased())
        }
    }

    /// A French number from Corsica has a letter in it: 1 85 05 2A 006 084 and its key.
    private static let corsican = PersonalDataPattern(
        #"(?<![\p{L}\p{N}])([1-478])[\s.\-]?(\d{2})[\s.\-]?(\d{2})[\s.\-]?(2[AB])[\s.\-]?(\d{3})[\s.\-]?(\d{3})[\s.\-]?(\d{2})(?!\p{N})"#
    )

    private func corsicanNumbers() -> [PersonalDataMatch] {
        Self.corsican.ranges(in: text).map { range in
            PersonalDataMatch(range: range, kind: .idNumber, key: text.substring(range).uppercased().filter { $0.isLetter || $0.isNumber })
        }
    }
}

/// Groups of a run read as one number.
private struct Window {
    let run: PersonalDataNumbers.Run
    let groups: Range<Int>
    let digits: String
    let text: PersonalDataText

    private var count: Int { digits.count }
    private var members: ArraySlice<PersonalDataNumbers.Group> { run.groups[groups] }
    private var shape: [Int] { members.map(\.digits.count) }
    private var gaps: ArraySlice<String> { run.gaps[groups.lowerBound..<(groups.upperBound - 1)] }
    var end: Int { members.last!.range.upperBound }
    var start: Int { hasPlus ? run.start : members.first!.range.lowerBound }
    private var hasPlus: Bool { groups.lowerBound == 0 && run.hasPlus }
    private var touchesLetters: Bool { members.first!.touchesBefore || members.last!.touchesAfter }
    private var isUniform: Bool { Set(gaps.map { $0.filter { !$0.isWhitespace } }).count <= 1 }

    private func match(_ kind: PersonalDataKind, range: Range<Int>? = nil, key: String? = nil) -> PersonalDataMatch {
        PersonalDataMatch(range: range ?? start..<end, kind: kind, key: key ?? digits)
    }

    // MARK: - Numbers with a check digit

    func proved() -> PersonalDataMatch? {
        if let identity = lettered() { return identity }
        guard !touchesLetters, !isYears else { return nil }
        if !hasPlus, isCard { return match(.card) }
        if !hasPlus, isFrenchNumber || isGermanTaxID || isSocialSecurityNumber { return match(.idNumber) }
        return nil
    }

    private var isCard: Bool {
        guard (13...19).contains(count), let first = digits.first, "23456".contains(first) else { return false }
        if PersonalDataChecks.luhn(digits) { return true }
        // Read out in a card's own groups it is a card, even with a digit misheard.
        return shape == [4, 4, 4, 4] || shape == [4, 6, 5]
    }

    private var isFrenchNumber: Bool {
        guard count == 15 || shape == [1, 2, 2, 2, 3, 3], let first = digits.first, "123478".contains(first) else { return false }
        let month = Int(digits.dropFirst(3).prefix(2)) ?? 0
        guard (1...12).contains(month) || (20...42).contains(month) || month >= 50 else { return false }
        return count == 13 || PersonalDataChecks.frenchKey(digits)
    }

    private var isGermanTaxID: Bool {
        guard count == 11, digits.first != "0", PersonalDataChecks.germanTaxID(digits) else { return false }
        return groups.count == 1 || shape == [2, 3, 3, 3] || Self.taxCue.isFound(in: lead)
    }

    /// By its form alone, 123-45-6789, since it has no check digit.
    private var isSocialSecurityNumber: Bool {
        guard shape == [3, 2, 4], isUniform, gaps.allSatisfy({ $0.count <= 3 && !$0.contains(".") && !$0.contains(",") }) else { return false }
        let area = Int(digits.prefix(3)) ?? 0
        return area != 0 && area != 666 && area < 900 && digits.dropFirst(3).prefix(2) != "00" && digits.suffix(4) != "0000"
    }

    private static let taxCue = PersonalDataPattern(#"steuer|identifikationsn|idnr|tax id"#)
    private static let documentCue = PersonalDataPattern(#"(?<!\p{L})(?:d\.?n\.?i|n\.?i\.?[ef]|documento|identidad)(?!\p{L})"#)
    private static let trailingLetter = PersonalDataPattern(#"^[\s.\-]{0,3}(\p{L})(?![\p{L}\p{N}])"#)
    private static let leadingLetter = PersonalDataPattern(#"(?<![\p{L}\p{N}])([XYZxyz])[\s.\-]{0,3}$"#)

    /// Spain's DNI, eight digits and a letter, and NIE, a letter, seven digits and a letter.
    private func lettered() -> PersonalDataMatch? {
        guard count == 8 || count == 7, !members.dropFirst().contains(where: \.touchesBefore),
              !members.dropLast().contains(where: \.touchesAfter), !hasPlus else { return nil }
        let tail = text.after(end, 5)
        guard let letter = Self.trailingLetter.firstGroup(1, in: tail)?.uppercased(), let place = tail.firstIndex(where: \.isLetter) else { return nil }
        let isWrittenAsCode = tail.first?.isLetter == true || tail[place].isUppercase
        let upper = end + tail.utf16.distance(from: tail.startIndex, to: place) + 1
        if count == 8 {
            guard members.first?.touchesBefore == false, isWrittenAsCode else { return nil }
            let proved = PersonalDataChecks.spanishLetter(digits) == letter
            guard proved || Self.documentCue.isFound(in: lead) else { return nil }
            return match(.idNumber, range: start..<upper, key: digits + letter)
        }
        let head = text.before(start, 5)
        guard let first = Self.leadingLetter.firstGroup(1, in: head)?.uppercased(), let lower = Self.leadingLetter.lastStart(in: head),
              let value = ["X": "0", "Y": "1", "Z": "2"][first], isWrittenAsCode,
              PersonalDataChecks.spanishLetter(value + digits) == letter || Self.documentCue.isFound(in: lead) else { return nil }
        return match(.idNumber, range: (start - head.utf16.count + lower)..<upper, key: first + digits + letter)
    }

    // MARK: - Phones

    /// Calling codes, with how many digits a number has after them.
    private static let countries: [(code: String, digits: ClosedRange<Int>)] = [
        ("39", 6...11), ("34", 9...9), ("33", 9...9), ("49", 6...13), ("44", 9...10), ("41", 9...9), ("43", 7...13), ("32", 8...9),
        ("31", 9...9), ("30", 10...10), ("36", 8...9), ("40", 9...9), ("45", 8...8), ("46", 7...10), ("47", 8...8), ("48", 9...9),
        ("61", 9...9), ("81", 9...10), ("86", 9...11), ("90", 10...10), ("91", 10...10), ("52", 10...11), ("54", 10...11), ("55", 10...11),
        ("57", 10...10), ("351", 9...9), ("352", 6...11), ("353", 7...9), ("377", 8...9), ("378", 6...10), ("355", 8...9), ("356", 8...8),
        ("358", 6...11), ("359", 8...9), ("380", 9...9), ("385", 8...9), ("386", 8...8), ("420", 9...9), ("421", 9...9), ("1", 10...10),
        ("7", 10...10),
    ]

    func phone() -> PersonalDataMatch? {
        guard !touchesLetters else { return nil }
        if let national = internationalPart { return phone(national) }
        return isPlain && readsAsPhone && cue != .other ? phone(digits) : nil
    }

    /// Any other run of digits someone says is their number.
    func announcedPhone() -> PersonalDataMatch? {
        !touchesLetters && isPlain && cue == .phone ? phone(digits) : nil
    }

    private func phone(_ national: String) -> PersonalDataMatch {
        let opensBracket = gaps.contains { $0.contains(")") && !$0.contains("(") } && text.before(start, 1) == "("
        return match(.phone, range: (opensBracket ? start - 1 : start)..<end, key: PersonalDataNumbers.phoneKey(of: national))
    }

    /// Nothing about the number says it is an amount, a date or a count.
    private var isPlain: Bool {
        !hasPlus && (6...15).contains(count) && !isYears && !startsWithDate && !isDecimal && !isCounting && !isGrouped && !isAmount
    }

    /// What follows the calling code of a number written with a plus or 00; nil for any other number.
    private var internationalPart: String? {
        var rest = digits
        if !hasPlus {
            guard digits.hasPrefix("00"), count >= 11 else { return nil }
            rest = String(digits.dropFirst(2))
        }
        for country in Self.countries where rest.hasPrefix(country.code) {
            let national = String(rest.dropFirst(country.code.count))
            // 0 in brackets, +49 (0) 30, is dialled only inside the country.
            let dialled = national.hasPrefix("0") && country.code != "39" ? String(national.dropFirst()) : national
            return country.digits.contains(dialled.count) ? dialled : nil
        }
        return hasPlus && (8...15).contains(rest.count) ? rest : nil
    }

    /// The number has the length and the opening digits of a phone's in one of the five languages' countries.
    private var readsAsPhone: Bool {
        if isPairs || isRound || Set(digits).count == 1 { return false }
        if members.count(where: \.isWord) > 0 || (groups.count >= 7 && shape.allSatisfy { $0 == 1 }) {
            return count >= 7 && shape.reduce(0, +) * 2 <= groups.count * 3
        }
        guard let first = digits.first else { return false }
        let isOnePiece = groups.count == 1
        let isPaired = shape.allSatisfy { $0 <= 2 }
        guard !isPaired || isUniform else { return false }
        switch count {
        case 7:
            return shape == [3, 4] && gaps.first == "-" && first != "0" && first != "1"
        case 8:
            return first == "0" && !isOnePiece
        case 9:
            if first == "0" { return true }
            return "6789".contains(first) && (isOnePiece || shape.allSatisfy { $0 <= 3 } || shape == [3, 6])
        case 10:
            if first == "0" { return true }
            if first == "3", digits.dropFirst().first != "0" { return true }
            return isNorthAmerican(digits)
        case 11:
            // "1. 212 555 0147" is the first line of a list.
            return first == "0" || (first == "1" && gaps.first?.contains(". ") != true && isNorthAmerican(String(digits.dropFirst())))
        case 12:
            return first == "0" && groups.count <= 5
        default:
            return false
        }
    }

    private func isNorthAmerican(_ ten: String) -> Bool {
        let places = Array(ten)
        guard places.count == 10, "23456789".contains(places[0]), "23456789".contains(places[3]) else { return false }
        return groups.count == 1 || shape.suffix(3) == [3, 3, 4] || shape == [3, 7] || shape == [6, 4] || shape.allSatisfy { $0 <= 3 }
    }

    // MARK: - What a phone number isn't

    private static let amountAfter = PersonalDataPattern(
        #"^\s{0,2}(?:€|\$|£|¥|%|°|(?:euros?|eur|usd|gbp|chf|dollars?|d[oó]lar(?:es)?|dollari|pounds?|sterline|libras|franchi|francs?|franken|mila|milion[ei]|miliard[oi]|millions?|mill[oó]n(?:es)?|millionen|billions?|milliards?|milliarden|thousand|hundred|mille|mil|tausend|cent[os]*|km|kg|mq|m²|chilometr[oi]|kil[oó]metros?|kilom[eè]tres?|kilometers?|kilometer|percent|per cento|por ciento|pour cent|prozent|people|persone|personas|personnes|personen|abitanti|habitantes|habitants|einwohner|views|visualizzazioni)(?![\p{L}\p{N}]))"#
    )
    private static let amountBefore = PersonalDataPattern(#"(?:€|\$|£|¥|(?<!\p{L})(?:eur|usd|gbp|chf))\s{0,2}$"#)

    private var isAmount: Bool {
        Self.amountAfter.isFound(in: text.after(end, 24)) || Self.amountBefore.isFound(in: text.before(start, 5))
    }

    private var isYears: Bool {
        members.allSatisfy { $0.digits.count == 4 && ("1800"..."2199").contains($0.digits) }
    }

    /// 23.12.2026, 23/12/26 or 2026-12-23 opens it.
    private var startsWithDate: Bool {
        func number(_ index: Int) -> Int { Int(run.groups[groups.lowerBound + index].digits) ?? 0 }
        if groups.count == 1 {
            return count == 8 && digits.hasPrefix("20") && (1...12).contains(Int(digits.dropFirst(4).prefix(2)) ?? 0)
                && (1...31).contains(Int(digits.suffix(2)) ?? 0)
        }
        guard groups.count >= 3 else { return false }
        let opening = Array(shape.prefix(3))
        let isYear = { (year: Int) in (1800...2199).contains(year) }
        if opening[0] <= 2, opening[1] <= 2, opening[2] == 4, isYear(number(2)) {
            return min(number(0), number(1)) <= 12 && max(number(0), number(1)) <= 31 && min(number(0), number(1)) > 0
        }
        if opening[0] == 4, opening[1] <= 2, opening[2] <= 2, isYear(number(0)) {
            return (1...12).contains(number(1)) && (1...31).contains(number(2))
        }
        return false
    }

    /// 0.1234567 or 3,1415926.
    private var isDecimal: Bool {
        guard groups.count == 2, let gap = gaps.first, gap == "." || gap == "," else { return false }
        return shape[0] == 1 || (gap == "," && shape[0] <= 3 && shape[1] > 4)
    }

    /// A round amount in thousands: 3.500.000.000 or 1 250 000.
    private var isGrouped: Bool {
        guard let first = gaps.first, first.count == 1, shape[0] <= 3 else { return false }
        return gaps.allSatisfy { $0 == first } && shape.dropFirst().allSatisfy { $0 == 3 } && digits.hasSuffix("000")
    }

    /// A list of round figures: 600, 750, 800.
    private var isRound: Bool {
        !gaps.isEmpty && gaps.allSatisfy { $0.contains(",") } && members.allSatisfy { $0.digits.count > 1 && $0.digits.hasSuffix("0") }
    }

    /// One, two, three, four …
    private var isCounting: Bool {
        guard groups.count >= 5 else { return false }
        let values = members.map { Int($0.digits) ?? 0 }
        return zip(values, values.dropFirst()).allSatisfy { $1 - $0 == 1 } || zip(values, values.dropFirst()).allSatisfy { $0 - $1 == 1 }
    }

    /// 09.30, 10.45, 11.15 or 20,5 21,3 22,8: times and decimals, joined one way inside each and another between two.
    private var isPairs: Bool {
        guard groups.count >= 4, let joint = gaps.first, joint == "." || joint == "," else { return false }
        return gaps.enumerated().allSatisfy { $0.offset.isMultiple(of: 2) ? $0.element == joint : $0.element.contains(where: \.isWhitespace) }
    }

    // MARK: - The words before it

    private enum Cue { case phone, other, none }

    private static let phoneCue = PersonalDataPattern(
        #"(?<!\p{L})(?:phone|telephone|cell(?:phone)?|mobile|call|text me|ring|dial|reach|whatsapp|fax|tel|telefon(?:o|isch|nummer|nummern)?|cellulare|chiam\p{L}+|recapito|m[oó]vil|ll[aá]m\p{L}+|tel[eé]fono|portable|t[eé]l[eé]phone|appel\p{L}*|joindre|rappel\p{L}*|handy\p{L}*|mobil\p{L}*|anruf\p{L}*|r[uü]ckruf\p{L}*|rufnummer|ruf\p{L}*)(?!\p{L})"#
    )
    private static let otherCue = PersonalDataPattern(
        #"(?<!\p{L})(?:order|ordine|ordini|pedido|commande|bestell\p{L}*|invoice|fattura|factura|facture|rechnung\p{L}*|ticket|protocoll?o|pratica|tracking|spedizione|codice|code|c[oó]digo|serial\p{L}*|serien\p{L}*|contract|contratto|contrato|contrat|vertrag\p{L}*|reference|riferimento|referencia|r[eé]f[eé]rence|booking|prenotazione|reserva|r[eé]servation|buchung\p{L}*|version\p{L}*|isbn|policy|polizza|p[oó]liza|flight|volo|vuelo|article|articolo|art[ií]culo|artikel\p{L}*)(?!\p{L})"#
    )
    /// Words that go with any number, so they count only when nothing else says which.
    private static let numberCue = PersonalDataPattern(#"(?<!\p{L})(?:number|numero|n[uú]mero|num[eé]ro|nummer)(?!\p{L})"#)

    private var lead: String { text.before(start, 60) }

    /// What the words before the number say it is: the nearest one decides, and one far off says nothing against a phone.
    private var cue: Cue {
        let lead = self.lead
        let phone = Self.phoneCue.lastStart(in: lead) ?? -1
        let other = Self.otherCue.lastStart(in: lead) ?? -1
        let number = Self.numberCue.lastStart(in: lead) ?? -1
        if phone > other { return .phone }
        // "Order number 415…" and "numero d'ordine 415…", not "… of the order. My number is 415…".
        if other >= 0, lead.utf16.count - other <= 32, number - other <= 14 { return .other }
        return lead.utf16.count - number <= 28 && number >= 0 ? .phone : .none
    }
}

/// The published checks that prove a number is what it looks like.
enum PersonalDataChecks {
    static func luhn(_ digits: String) -> Bool {
        var sum = 0
        for (index, character) in digits.reversed().enumerated() {
            guard let digit = character.wholeNumberValue else { return false }
            let doubled = index.isMultiple(of: 2) ? digit : digit * 2
            sum += doubled > 9 ? doubled - 9 : doubled
        }
        return sum > 0 && sum.isMultiple(of: 10)
    }

    /// ISO 7064 mod 97-10 over the code with its first four characters moved to the end.
    static func iban(_ code: String) -> Bool {
        var remainder = 0
        for character in code.dropFirst(4) + code.prefix(4) {
            guard let value = Int(String(character), radix: 36) else { return false }
            remainder = (remainder * (value > 9 ? 100 : 10) + value) % 97
        }
        return remainder == 1
    }

    /// The control letter of an Italian codice fiscale.
    static func fiscalCode(_ code: String) -> Bool {
        let odd = [1, 0, 5, 7, 9, 13, 15, 17, 19, 21, 2, 4, 18, 20, 11, 3, 6, 8, 12, 14, 16, 10, 22, 25, 24, 23]
        let places = Array(code)
        guard places.count == 16, let control = places[15].asciiValue else { return false }
        var sum = 0
        for (index, character) in places.dropLast().enumerated() {
            guard let value = Int(String(character), radix: 36) else { return false }
            let place = value > 9 ? value - 10 : value
            sum += index.isMultiple(of: 2) ? odd[place] : place
        }
        return Int(control) == 65 + sum % 26
    }

    /// The letter a Spanish DNI number ends with.
    static func spanishLetter(_ digits: String) -> String? {
        guard let number = Int(digits) else { return nil }
        return String(Array("TRWAGMYFPDXBNJZSQVHLCKE")[number % 23])
    }

    /// A French number's last two digits: 97 less the remainder of the first thirteen.
    static func frenchKey(_ digits: String) -> Bool {
        guard digits.count == 15, let number = Int(digits.prefix(13)), let key = Int(digits.suffix(2)) else { return false }
        return 97 - number % 97 == key
    }

    /// A German Steuer-ID: ISO 7064 mod 11,10, with one of its first ten digits there twice or three times.
    static func germanTaxID(_ digits: String) -> Bool {
        let places = digits.compactMap(\.wholeNumberValue)
        guard places.count == 11 else { return false }
        let repeats = Dictionary(places.dropLast().map { ($0, 1) }, uniquingKeysWith: +).values.max() ?? 0
        guard (2...3).contains(repeats) else { return false }
        var product = 10
        for digit in places.dropLast() {
            let sum = (digit + product) % 10
            product = (sum == 0 ? 10 : sum) * 2 % 11
        }
        return (11 - product) % 10 == places[10]
    }
}
