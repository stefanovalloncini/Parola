import Foundation
import os

/// Rewrites numbers, times, dates, percentages, currency amounts and a handful of abbreviations into words for
/// text-to-speech engines that read digits aloud, and strips emoji, URLs and bracketed non-speech markers (`[Music]`).
/// English, Italian, Spanish, German, French and Portuguese get the full rules; any other language only gets the
/// stripping and its integers, space-grouped ones included. Pure; never changes text outside a matched span.
public enum SpokenTextNormalizer {
    public static func normalize(_ text: String, language: String) -> String {
        let stripped = strippingNonSpeech(text)
        let code = SpokenLanguage.baseCode(language)
        guard let rules = SpokenRules.rules(for: code) else {
            return normalizingPlainIntegers(stripped, locale: Locale(identifier: code))
        }
        return normalizing(stripped, rules)
    }

    /// Drops emoji, URLs and bracketed non-speech markers for any renderer, whether or not it expands numbers.
    public static func strippingNonSpeechText(_ text: String) -> String {
        finish(strippingNonSpeech(text))
    }

    private static func normalizing(_ text: String, _ rules: SpokenRules) -> String {
        var result = replacingAbbreviations(text, table: rules.abbreviations)
        if rules.language == .it { result = replacingItalianAbbreviations(result) }
        result = protectingTokens(result)
        result = replacingISODates(result, rules)
        result = replacingNumericDates(result, rules)
        result = replacingGermanDayMonth(result, rules)
        result = replacingTimes(result, rules)
        result = replacingDigitByDigitRuns(result, rules)
        result = replacingDegrees(result, rules)
        result = replacingUnitRanges(result, rules)
        result = replacingRanges(result, rules)
        result = replacingNegativeNumbers(result, rules)
        result = replacingCurrency(result, rules)
        result = replacingPercent(result, rules)
        result = replacingOrdinals(result, rules)
        result = replacingVersionStrings(result, rules)
        switch rules.language {
        case .en:
            result = replacingEnglishDates(result, rules)
            result = replacingEnglishDecades(result, rules)
            result = replacingEnglishYears(result, rules)
        case .it:
            result = replacingItalianFirstOfMonth(result, rules)
        default:
            break
        }
        result = replacingFractions(result, rules)
        result = droppingDigitSlashes(result)
        result = replacingPlainNumbers(result, rules)
        return finish(restoringParked(result))
    }

    // MARK: - Abbreviations

    private static func replacingAbbreviations(_ text: String, table: [(String, String)]) -> String {
        guard !table.isEmpty else { return text }
        let lookup = Dictionary(uniqueKeysWithValues: table)
        let alternatives = table.map { NSRegularExpression.escapedPattern(for: $0.0) }
        let pattern = "\\b(?:" + alternatives.joined(separator: "|") + ")"
        return replaceMatches(pattern: pattern, in: text) { match, ns in
            lookup[ns.substring(with: match.range)]
        }
    }

    private static let italianTitles: [String: String] = [
        "dott.ssa": "dottoressa", "sig.ra": "signora", "dott.": "dottor", "sig.": "signor",
        "ing.": "ingegner", "avv.": "avvocato", "prof.": "professor",
    ]

    /// Capitalised words that open an Italian sentence far more often than they name someone.
    private static let italianSentenceOpeners: Set<String> = [
        "a", "abbiamo", "adesso", "al", "alla", "allora", "anche", "ancora", "bene", "c'è", "che", "ci", "come", "con",
        "così", "da", "dal", "del", "della", "di", "dopo", "dove", "e", "è", "ecco", "gli", "ha", "hanno", "ho", "i", "ieri",
        "il", "in", "io", "la", "le", "lei", "lo", "lui", "ma", "mi", "nel", "nella", "no", "noi", "non", "oggi", "ok",
        "okay", "ora", "per", "perché", "però", "poi", "prima", "quando", "quindi", "se", "si", "sì", "sono", "su", "sul",
        "tu", "un", "una", "uno", "voi",
    ]

    /// A title expands only before a name and "pag." only before a number, so a full stop that ends a sentence stays one;
    /// "ecc." keeps its full stop when the sentence ends there.
    private static func replacingItalianAbbreviations(_ text: String) -> String {
        let titles = italianTitles.keys.sorted { $0.count > $1.count }.map { title in
            "[" + title.prefix(1).uppercased() + title.prefix(1) + "]" + NSRegularExpression.escapedPattern(for: String(title.dropFirst()))
        }.joined(separator: "|")
        var result = replaceMatches(pattern: #"\b(\#(titles))(?=\s+(\p{Lu}[\p{L}'’]*))"#, in: text) { match, ns in
            let written = ns.substring(with: match.range(at: 1))
            let next = ns.substring(with: match.range(at: 2)).lowercased().replacingOccurrences(of: "’", with: "'")
            guard !italianSentenceOpeners.contains(next), let word = italianTitles[written.lowercased()] else { return nil }
            return written.first?.isUppercase == true ? word.prefix(1).uppercased() + word.dropFirst() : word
        }
        result = replaceMatches(pattern: #"\b([Pp])ag\.(?=\s*\d)"#, in: result) { match, ns in
            ns.substring(with: match.range(at: 1)) == "P" ? "Pagina" : "pagina"
        }
        return replaceMatches(pattern: #"\b([Ee])cc\.(\s*$|\s+(?=\p{Lu}))?"#, in: result) { match, ns in
            let word = ns.substring(with: match.range(at: 1)) == "E" ? "Eccetera" : "eccetera"
            let end = match.range(at: 2)
            return end.location == NSNotFound ? word : word + "." + ns.substring(with: end)
        }
    }

    // MARK: - Parked spans

    private static let parkedDigitBase: UInt32 = 0xE000
    private static let parkedMarks: [Character: UInt32] = ["-": 0xE00A, ".": 0xE00B, ",": 0xE00C]

    /// Maps a span to private-use characters one-for-one, so no other rule sees it until `restoringParked` maps it back.
    private static func parked(_ raw: String) -> String {
        String(raw.map { character -> Character in
            if let ascii = character.asciiValue, (0x30...0x39).contains(ascii) {
                return Character(Unicode.Scalar(parkedDigitBase + UInt32(ascii - 0x30))!)
            }
            return parkedMarks[character].map { Character(Unicode.Scalar($0)!) } ?? character
        })
    }

    private static func restoringParked(_ text: String) -> String {
        let restored = Dictionary(uniqueKeysWithValues: parkedMarks.map { ($0.value, $0.key) })
        return String(text.map { character -> Character in
            guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else { return character }
            if (parkedDigitBase...parkedDigitBase + 9).contains(scalar.value) {
                return Character(Unicode.Scalar(0x30 + (scalar.value - parkedDigitBase))!)
            }
            return restored[scalar.value] ?? character
        })
    }

    /// A word glued to a number with a dash ("GPT-4.5", "COVID-19") is a name: it stays as written.
    private static func protectingTokens(_ text: String) -> String {
        replaceMatches(pattern: #"(?<![\p{L}\d])\p{L}[\p{L}\d]*-\d+(?:[.,]\d+)*"#, in: text) { match, ns in
            parked(ns.substring(with: match.range))
        }
    }

    // MARK: - Dates

    /// "2026-10-06" reads as a date, not a dash-joined ID. An out-of-range month or day is parked.
    private static func replacingISODates(_ text: String, _ rules: SpokenRules) -> String {
        replaceMatches(pattern: #"\b(\d{4})-(\d{2})-(\d{2})\b"#, in: text) { match, ns in
            guard let year = Int(ns.substring(with: match.range(at: 1))),
                  let month = Int(ns.substring(with: match.range(at: 2))),
                  let day = Int(ns.substring(with: match.range(at: 3))),
                  (1...12).contains(month), (1...31).contains(day) else {
                return parked(ns.substring(with: match.range))
            }
            return rules.date(day: day, month: month, year: year, germanEnding: germanDayEnding(before: match.range, in: ns, rules))
        }
    }

    /// Day, month and year with one separator: D/M/YYYY, D.M.YYYY, and M/D/YYYY in English.
    private static func replacingNumericDates(_ text: String, _ rules: SpokenRules) -> String {
        replaceMatches(pattern: #"(?<![\d/.])(\d{1,2})([/.])(\d{1,2})\2(\d{4})(?![\d/]|\.\d)"#, in: text) { match, ns in
            let separator = ns.substring(with: match.range(at: 2))
            guard let first = Int(ns.substring(with: match.range(at: 1))),
                  let second = Int(ns.substring(with: match.range(at: 3))),
                  let year = Int(ns.substring(with: match.range(at: 4))),
                  (1000...2999).contains(year) else { return nil }
            if rules.language == .en, separator != "/" { return nil }
            var (day, month) = rules.language == .en ? (second, first) : (first, second)
            if rules.language == .en, month > 12, day <= 12 { swap(&day, &month) }
            guard (1...12).contains(month), isValidDate(day: day, month: month, year: year) else { return nil }
            return rules.date(day: day, month: month, year: year, germanEnding: germanDayEnding(before: match.range, in: ns, rules))
        }
    }

    /// "17. Oktober": German writes the day of the month with a dot.
    private static func replacingGermanDayMonth(_ text: String, _ rules: SpokenRules) -> String {
        guard rules.language == .de else { return text }
        let monthPattern = rules.months.joined(separator: "|")
        return replaceMatches(pattern: #"(?<![\d.,])(\d{1,2})\.(\s+)(\#(monthPattern))\b"#, in: text) { match, ns in
            guard let day = Int(ns.substring(with: match.range(at: 1))), (1...31).contains(day) else { return nil }
            let ending = germanDayEnding(before: match.range, in: ns, rules)
            return rules.germanOrdinal(day) + ending + ns.substring(with: match.range(at: 2)) + ns.substring(with: match.range(at: 3))
        }
    }

    private static func isValidDate(day: Int, month: Int, year: Int) -> Bool {
        DateComponents(calendar: Calendar(identifier: .gregorian), year: year, month: month, day: day).isValidDate
    }

    private static let germanDativeLeads: [[String]] = [
        ["am"], ["vom"], ["zum"], ["bis", "zum"], ["seit", "dem"], ["ab", "dem"], ["den"], ["dem"],
    ]

    /// The ending after the stem "siebzehnte": "n" after am, vom, zum, bis zum, seit dem, ab dem, den and dem, none after der, else "r".
    private static func germanDayEnding(before range: NSRange, in ns: NSString, _ rules: SpokenRules) -> String {
        guard rules.language == .de else { return "r" }
        let words = ns.substring(to: range.location)
            .split(whereSeparator: { $0.isWhitespace })
            .suffix(2)
            .map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        if germanDativeLeads.contains(where: { lead in words.suffix(lead.count).elementsEqual(lead) }) { return "n" }
        return words.last == "der" ? "" : "r"
    }

    // MARK: - Times

    private static let timeHourMinute = #"(2[0-4]|[01]?\d):([0-5]\d)"#
    private static let timeHourOnly = #"(2[0-4]|[01]?\d)"#

    /// Runs before the range rule, so "10:30-11:00" and "10:30-11" read as time ranges and never leave a colon or a dash behind.
    private static func replacingTimes(_ text: String, _ rules: SpokenRules) -> String {
        let connector = rules.rangeWord
        let end = rules.clockEndPattern
        var result = rules.language == .en ? replacingMeridiemTimes(text, rules) : text
        result = replaceMatches(pattern: #"\b\#(timeHourMinute)-\#(timeHourMinute)\#(end)"#, in: result) { match, ns in
            guard let hour1 = Int(ns.substring(with: match.range(at: 1))),
                  let minute1 = Int(ns.substring(with: match.range(at: 2))),
                  let hour2 = Int(ns.substring(with: match.range(at: 3))),
                  let minute2 = Int(ns.substring(with: match.range(at: 4))) else { return nil }
            let first = rules.time(hour: hour1, minute: minute1, inRange: true)
            let second = rules.time(hour: hour2, minute: minute2, inRange: true)
            return first + " " + connector + " " + second
        }
        result = replaceMatches(pattern: #"\b\#(timeHourMinute)-\#(timeHourOnly)(?!:)\#(end)"#, in: result) { match, ns in
            guard let hour1 = Int(ns.substring(with: match.range(at: 1))),
                  let minute1 = Int(ns.substring(with: match.range(at: 2))),
                  let hour2 = Int(ns.substring(with: match.range(at: 3))) else { return nil }
            let first = rules.time(hour: hour1, minute: minute1, inRange: true)
            let second = rules.time(hour: hour2, minute: 0, inRange: true)
            return first + " " + connector + " " + second
        }
        result = replaceMatches(pattern: #"\b\#(timeHourOnly)-\#(timeHourMinute)\#(end)"#, in: result) { match, ns in
            guard let hour1 = Int(ns.substring(with: match.range(at: 1))),
                  let hour2 = Int(ns.substring(with: match.range(at: 2))),
                  let minute2 = Int(ns.substring(with: match.range(at: 3))) else { return nil }
            let first = rules.time(hour: hour1, minute: 0, inRange: true)
            let second = rules.time(hour: hour2, minute: minute2, inRange: true)
            return first + " " + connector + " " + second
        }
        if rules.language == .fr { result = replacingFrenchHourMarks(result, rules) }
        if rules.language == .it { result = replacingItalianDottedTimes(result, rules) }
        result = replaceMatches(pattern: #"\b\#(timeHourMinute)\#(end)"#, in: result) { match, ns in
            guard let hour = Int(ns.substring(with: match.range(at: 1))),
                  let minute = Int(ns.substring(with: match.range(at: 2))) else { return nil }
            return rules.time(hour: hour, minute: minute)
        }
        // Anything else shaped like "number:number" isn't a valid time; decline the reading but never leave the colon behind.
        return replaceMatches(pattern: #"\b(\d+):(\d+)\b"#, in: result) { match, ns in
            guard let first = Int(ns.substring(with: match.range(at: 1))),
                  let second = Int(ns.substring(with: match.range(at: 2))) else { return nil }
            return rules.cardinal(first) + " " + rules.cardinal(second)
        }
    }

    /// "3pm", "3 p.m.", "10:30am" read as "three p m", "ten thirty a m". A closing dot stays only where a sentence can end.
    private static func replacingMeridiemTimes(_ text: String, _ rules: SpokenRules) -> String {
        replaceMatches(pattern: #"(?<![\d:.])\b(1[0-2]|0?[1-9])(?::([0-5]\d))?\s?([AaPp])\.?[Mm]\b(\.)?"#, in: text) { match, ns in
            guard let hour = Int(ns.substring(with: match.range(at: 1))) else { return nil }
            let minuteRange = match.range(at: 2)
            let minute = minuteRange.location == NSNotFound ? 0 : Int(ns.substring(with: minuteRange)) ?? 0
            let meridiem = ns.substring(with: match.range(at: 3)).lowercased() + " m"
            var spoken = rules.time(hour: hour, minute: minute, meridiem: meridiem)
            if match.range(at: 4).location != NSNotFound {
                let after = ns.substring(from: match.range.location + match.range.length).drop(while: \.isWhitespace)
                if after.isEmpty || after.first?.isUppercase == true { spoken += "." }
            }
            return spoken
        }
    }

    /// "14h30" and "14h" read as "quatorze heures trente" and "quatorze heures".
    private static func replacingFrenchHourMarks(_ text: String, _ rules: SpokenRules) -> String {
        replaceMatches(pattern: #"(?<![\d\p{L}:])(2[0-4]|[01]?\d)\s?[hH](?:\s?([0-5]\d))?(?![\p{L}\d])"#, in: text) { match, ns in
            guard let hour = Int(ns.substring(with: match.range(at: 1))) else { return nil }
            let minuteRange = match.range(at: 2)
            let minute = minuteRange.location == NSNotFound ? 0 : Int(ns.substring(with: minuteRange)) ?? 0
            return rules.time(hour: hour, minute: minute)
        }
    }

    /// Italian writes "alle 10.30"; the lead word tells a time from a version.
    private static func replacingItalianDottedTimes(_ text: String, _ rules: SpokenRules) -> String {
        let leads = "entro le|verso le|alle|dalle|ore|le"
        let pattern = #"\b(\#(leads))(\s+)(2[0-4]|[01]?\d)\.([0-5]\d)\b"#
        return replaceMatches(pattern: pattern, options: [.caseInsensitive], in: text) { match, ns in
            guard let hour = Int(ns.substring(with: match.range(at: 3))),
                  let minute = Int(ns.substring(with: match.range(at: 4))) else { return nil }
            return ns.substring(with: match.range(at: 1)) + ns.substring(with: match.range(at: 2))
                + rules.time(hour: hour, minute: minute)
        }
    }

    // MARK: - Digit runs (phone numbers and IDs)

    /// A "+" number, or 7+ digits in space or dash separated groups, is a phone number or an ID: each digit alone, groups paused with a comma.
    private static func replacingDigitByDigitRuns(_ text: String, _ rules: SpokenRules) -> String {
        var result = replaceMatches(pattern: #"\+\d(?:[\d \-]*\d)?"#, in: text) { match, ns in
            let raw = ns.substring(with: match.range).dropFirst()
            return spellingDigitGroups(raw, rules)
        }
        result = replaceMatches(pattern: #"\b\d+(?:[ -]\d+)+\b"#, in: result) { match, ns in
            let raw = ns.substring(with: match.range)
            guard raw.filter(\.isNumber).count >= 7 else { return nil }
            if rules.language == .fr, raw.range(of: #"^\d{1,3}( \d{3})+$"#, options: .regularExpression) != nil { return nil }
            return spellingDigitGroups(Substring(raw), rules)
        }
        return result
    }

    private static func spellingDigitGroups(_ raw: Substring, _ rules: SpokenRules) -> String {
        raw.split(whereSeparator: { $0 == " " || $0 == "-" })
            .map { rules.spellDigits(String($0)) }
            .joined(separator: ", ")
    }

    // MARK: - Ranges

    /// "10-12" reads as "ten to twelve"/"dieci a dodici", not a bare spelled hyphen.
    private static func replacingRanges(_ text: String, _ rules: SpokenRules) -> String {
        let number = "(?:\(rules.numberPattern))"
        return replaceMatches(pattern: #"(?<![\d.,])(\#(number))-(\#(number))(?![\d]|[.,]\d)"#, in: text) { match, ns in
            guard let first = rules.spell(ns.substring(with: match.range(at: 1))),
                  let second = rules.spell(ns.substring(with: match.range(at: 2))) else { return nil }
            return first + " " + rules.rangeWord + " " + second
        }
    }

    /// "10-20%", "$5-10 million" and "5-10 €": the percent sign or the currency belongs to the range's last number, so it runs before the plain range.
    private static func replacingUnitRanges(_ text: String, _ rules: SpokenRules) -> String {
        let number = "(?:\(rules.numberPattern))"
        let symbol = rules.symbolPattern
        let scale = rules.scalePattern
        let pattern = #"(?<![\d.,])(?:(\#(symbol))\s?)?(\#(number))-(\#(number))(?:\s*(\#(scale))\b)?(?:\s?(%|\#(symbol)))?(?![\d]|[.,]\d)"#
        return replaceMatches(pattern: pattern, options: [.caseInsensitive], in: text) { match, ns in
            let leading = match.range(at: 1)
            let scaleRange = match.range(at: 4)
            let trailing = match.range(at: 5)
            guard (leading.location == NSNotFound) != (trailing.location == NSNotFound) else { return nil }
            let mark = ns.substring(with: leading.location == NSNotFound ? trailing : leading)
            let firstRaw = ns.substring(with: match.range(at: 2))
            let secondRaw = ns.substring(with: match.range(at: 3))
            if mark == "%" {
                guard scaleRange.location == NSNotFound,
                      let first = rules.spell(firstRaw, noun: rules.percentWord),
                      let second = rules.spell(secondRaw, noun: rules.percentWord) else { return nil }
                return first + " " + rules.rangeWord + " " + second + " " + rules.percentWord
            }
            guard let first = rules.spell(firstRaw),
                  let second = rules.money(
                      secondRaw,
                      scale: scaleRange.location == NSNotFound ? nil : ns.substring(with: scaleRange),
                      currency: rules.currency(forSymbol: mark)
                  ) else { return nil }
            return first + " " + rules.rangeWord + " " + second
        }
    }

    // MARK: - Degrees

    /// "20°C" and "10-20°F" read as degrees; a bare "20°" is degrees in English, German and French, an ordinal elsewhere.
    private static func replacingDegrees(_ text: String, _ rules: SpokenRules) -> String {
        let number = "(?:\(rules.numberPattern))"
        let pattern = #"(?<![\w.,])(?:(\#(number))-)?([-\u2212])?(\#(number))(?:\s?[°º]\s?([CF])(?![\p{L}\d])|\s?°(?![\p{L}\d]))"#
        let bareIsOrdinal = rules.language == .it || rules.language == .es || rules.language == .pt
        return replaceMatches(pattern: pattern, in: text) { match, ns in
            let scaleRange = match.range(at: 4)
            if scaleRange.location == NSNotFound, bareIsOrdinal { return nil }
            let raw = ns.substring(with: match.range(at: 3))
            guard let amount = rules.spell(raw) else { return nil }
            let parts = rules.components(of: raw)
            let isOne = parts.whole == "1" && parts.fraction == nil
            var spoken = amount + " " + rules.degreeWord(plural: !isOne)
            if scaleRange.location != NSNotFound {
                spoken += ns.substring(with: scaleRange) == "C" ? " Celsius" : " Fahrenheit"
            }
            if match.range(at: 2).location != NSNotFound { spoken = rules.minusWord + " " + spoken }
            let startRange = match.range(at: 1)
            guard startRange.location != NSNotFound else { return spoken }
            guard let start = rules.spell(ns.substring(with: startRange)) else { return nil }
            return start + " " + rules.rangeWord + " " + spoken
        }
    }

    // MARK: - Negative numbers

    /// A "-" or "−" at a word start reads as "minus"; the word after is captured to choose "un"/"una"/"ein" and handed back unchanged.
    private static func replacingNegativeNumbers(_ text: String, _ rules: SpokenRules) -> String {
        let pattern = #"(?<![\w.,])[-\u2212](\#(rules.numberPattern))(?:(\s+)(\p{L}+))?"#
        return replaceMatches(pattern: pattern, in: text) { match, ns in
            let followingWord = match.range(at: 3).location != NSNotFound ? ns.substring(with: match.range(at: 3)) : nil
            guard let numeral = rules.spell(ns.substring(with: match.range(at: 1)), noun: followingWord) else { return nil }
            guard let followingWord else { return rules.minusWord + " " + numeral }
            return rules.minusWord + " " + numeral + ns.substring(with: match.range(at: 2)) + followingWord
        }
    }

    // MARK: - Currency

    /// "$3.50", "3,50 €", "€ 1.200", "R$ 5", "$3.2 million" and "1.250 euro": a number and the currency, cents, or a scale word then the currency.
    private static func replacingCurrency(_ text: String, _ rules: SpokenRules) -> String {
        let number = "(?:\(rules.numberPattern))"
        let symbol = rules.symbolPattern
        let scale = rules.scalePattern
        let abbreviations = rules.scaleAbbreviations
        let abbreviated = abbreviations.isEmpty ? "" : "|(" + abbreviations.keys.sorted { $0.count > $1.count }.joined(separator: "|") + ")"
        var result = replaceMatches(
            pattern: #"(\#(symbol))\s?(\#(number))(?:\s*(\#(scale))\b\#(abbreviated)\b)?"#, options: [.caseInsensitive], in: text
        ) { match, ns in
            var scale = match.range(at: 3).location == NSNotFound ? nil : ns.substring(with: match.range(at: 3))
            if scale == nil, match.numberOfRanges > 4, match.range(at: 4).location != NSNotFound {
                scale = abbreviations[ns.substring(with: match.range(at: 4)).lowercased()]
            }
            return rules.money(
                ns.substring(with: match.range(at: 2)),
                scale: scale,
                currency: rules.currency(forSymbol: ns.substring(with: match.range(at: 1)))
            )
        }
        result = replaceMatches(
            pattern: #"(\#(number))(?:\s*(\#(scale)))?\s?(\#(symbol))"#, options: [.caseInsensitive], in: result
        ) { match, ns in
            let scaleRange = match.range(at: 2)
            return rules.money(
                ns.substring(with: match.range(at: 1)),
                scale: scaleRange.location == NSNotFound ? nil : ns.substring(with: scaleRange),
                currency: rules.currency(forSymbol: ns.substring(with: match.range(at: 3)))
            )
        }
        return replaceMatches(
            pattern: #"(\#(number))\s+(\#(rules.currencyWordPattern))\b"#, options: [.caseInsensitive], in: result
        ) { match, ns in
            rules.money(
                ns.substring(with: match.range(at: 1)), scale: nil,
                currency: rules.currency(forWord: ns.substring(with: match.range(at: 2)))
            )
        }
    }

    // MARK: - Percent

    private static func replacingPercent(_ text: String, _ rules: SpokenRules) -> String {
        replaceMatches(pattern: #"(\#(rules.numberPattern))\s*%"#, in: text) { match, ns in
            rules.spell(ns.substring(with: match.range(at: 1)), noun: rules.percentWord).map { $0 + " " + rules.percentWord }
        }
    }

    // MARK: - Ordinals

    /// "21st", "2°", "1ª", "2.º", "1er", "3ème" read as the ordinal word.
    private static func replacingOrdinals(_ text: String, _ rules: SpokenRules) -> String {
        switch rules.language {
        case .en:
            return replaceMatches(pattern: #"(?<![\p{L}\d])(\d+)(?:st|nd|rd|th)(?![\p{L}\d])"#, options: [.caseInsensitive], in: text) { match, ns in
                Int(ns.substring(with: match.range(at: 1))).map(rules.englishOrdinal)
            }
        case .it, .es, .pt:
            return replaceMatches(pattern: #"(?<![\p{L}\d.,])(\d+)\.?([°ºª])"#, in: text) { match, ns in
                guard let value = Int(ns.substring(with: match.range(at: 1))) else { return nil }
                return rules.ordinal(value, feminine: ns.substring(with: match.range(at: 2)) == "ª")
            }
        case .fr:
            return replaceMatches(
                pattern: #"(?<![\p{L}\d.,])(\d+)(er|re|ère|ere|e|ème|eme|è)(?![\p{L}\d])"#, options: [.caseInsensitive], in: text
            ) { match, ns in
                guard let value = Int(ns.substring(with: match.range(at: 1))) else { return nil }
                let suffix = ns.substring(with: match.range(at: 2)).lowercased()
                return rules.ordinal(value, feminine: ["re", "ère", "ere"].contains(suffix))
            }
        case .de:
            return text
        }
    }

    // MARK: - Version strings

    /// "2.0.1" is a version: each part spelled alone and joined with "point". Outside English one dot is enough, unless it groups thousands.
    private static func replacingVersionStrings(_ text: String, _ rules: SpokenRules) -> String {
        let dots = rules.language == .en ? 2 : 1
        return replaceMatches(pattern: #"(?<![\d.,])\d+(?:\.\d+){\#(dots),}(?![.,]?\d)"#, in: text) { match, ns in
            let raw = ns.substring(with: match.range)
            if rules.isGroupedDottedShape(raw) { return nil }
            var words: [String] = []
            for segment in raw.split(separator: ".", omittingEmptySubsequences: false) {
                guard let value = Int(segment) else { return nil }
                words.append(rules.cardinal(value))
            }
            return words.joined(separator: " \(rules.versionWord) ")
        }
    }

    // MARK: - English dates, decades and years

    private static func replacingEnglishDates(_ text: String, _ rules: SpokenRules) -> String {
        let monthPattern = rules.months.joined(separator: "|")
        var result = replaceMatches(pattern: #"\b(\#(monthPattern))\s+(\d{1,2})\b"#, in: text) { match, ns in
            let month = ns.substring(with: match.range(at: 1))
            guard let day = Int(ns.substring(with: match.range(at: 2))) else { return nil }
            return month + " " + rules.englishOrdinal(day)
        }
        result = replaceMatches(pattern: #"\b(\d{1,2})\s+(\#(monthPattern))\b"#, in: result) { match, ns in
            guard let day = Int(ns.substring(with: match.range(at: 1))) else { return nil }
            return ns.substring(with: match.range(at: 2)) + " " + rules.englishOrdinal(day)
        }
        return result
    }

    private static let englishDecades = [
        10: "tens", 20: "twenties", 30: "thirties", 40: "forties", 50: "fifties",
        60: "sixties", 70: "seventies", 80: "eighties", 90: "nineties",
    ]

    /// "1990s" reads as "nineteen nineties", "80s" and "'80s" as "eighties".
    private static func replacingEnglishDecades(_ text: String, _ rules: SpokenRules) -> String {
        var result = replaceMatches(pattern: #"(?<![\p{L}\d.,])(1[1-9]|20)(\d)0s\b"#, in: text) { match, ns in
            guard let high = Int(ns.substring(with: match.range(at: 1))),
                  let tens = Int(ns.substring(with: match.range(at: 2))) else { return nil }
            if tens == 0 { return high == 20 ? "two thousands" : rules.cardinal(high) + " hundreds" }
            return rules.cardinal(high) + " " + (englishDecades[tens * 10] ?? "")
        }
        result = replaceMatches(pattern: #"(?<![\p{L}\d.,])['’]?([1-9])0s\b"#, in: result) { match, ns in
            Int(ns.substring(with: match.range(at: 1))).flatMap { englishDecades[$0 * 10] }
        }
        return result
    }

    /// A standalone 4-digit number in 1100–2099 reads as a year ("twenty twenty-six"), also before a closing "." or ",".
    private static func replacingEnglishYears(_ text: String, _ rules: SpokenRules) -> String {
        replaceMatches(pattern: #"(?<!\d)(?<!\d[.,])(1[1-9]\d{2}|20\d{2})(?!\d)(?![.,]\d)"#, in: text) { match, ns in
            Int(ns.substring(with: match.range(at: 1))).map(rules.englishYear)
        }
    }

    // MARK: - Italian first of the month

    private static let italianArticleBeforePrimo = ["l": "il", "dell": "del", "all": "al", "dall": "dal", "nell": "nel", "sull": "sul"]

    /// The first of the month is "primo" in Italian, never "uno"; "l'1 marzo" becomes "il primo marzo".
    private static func replacingItalianFirstOfMonth(_ text: String, _ rules: SpokenRules) -> String {
        let monthPattern = rules.months.joined(separator: "|")
        let articles = italianArticleBeforePrimo.keys.sorted { $0.count > $1.count }.joined(separator: "|")
        let pattern = #"(?:\b(\#(articles))['’])?\b1°?\s+(\#(monthPattern))\b"#
        return replaceMatches(pattern: pattern, options: [.caseInsensitive], in: text) { match, ns in
            let month = ns.substring(with: match.range(at: 2))
            guard match.range(at: 1).location != NSNotFound else { return "primo " + month }
            let written = ns.substring(with: match.range(at: 1))
            var article = italianArticleBeforePrimo[written.lowercased()] ?? "il"
            if written.first?.isUppercase == true { article = article.prefix(1).uppercased() + article.dropFirst() }
            return article + " primo " + month
        }
    }

    // MARK: - Fractions

    /// "1/2", "3/4": a part of a whole up to tenths. "24/7", "9/11", a date's "1/2/2026" and "on 3/4" stay numbers.
    private static func replacingFractions(_ text: String, _ rules: SpokenRules) -> String {
        let dateWords: String
        switch rules.language {
        case .en: dateWords = "on"
        case .it: dateWords = "il|al|dal"
        default: return text
        }
        let pattern = #"(?<![\d/.,])(?<!\b(?:\#(dateWords))\s)([1-9])/(\d{1,2})(?![\d/])"#
        return replaceMatches(pattern: pattern, options: [.caseInsensitive], in: text) { match, ns in
            guard let numerator = Int(ns.substring(with: match.range(at: 1))),
                  let denominator = Int(ns.substring(with: match.range(at: 2))) else { return nil }
            return rules.fraction(numerator, over: denominator)
        }
    }

    // MARK: - Plain numbers

    /// "24/7" is two numbers, not a date or a fraction.
    private static func droppingDigitSlashes(_ text: String) -> String {
        replaceMatches(pattern: #"(?<=\d)/(?=\d)"#, in: text) { _, _ in " " }
    }

    /// The word after a number is captured to choose "un"/"una"/"ein" and handed back unchanged.
    private static func replacingPlainNumbers(_ text: String, _ rules: SpokenRules) -> String {
        let decimal = NSRegularExpression.escapedPattern(for: String(rules.decimalMark))
        return replaceMatches(pattern: #"(?<![\p{L}-])\b(\#(rules.numberPattern))\b(?!\#(decimal)\d)(?:(\s+)(\p{L}+))?"#, in: text) { match, ns in
            let followingWord = match.range(at: 3).location != NSNotFound ? ns.substring(with: match.range(at: 3)) : nil
            guard let numeral = rules.spell(ns.substring(with: match.range(at: 1)), noun: followingWord) else { return nil }
            guard let followingWord else { return numeral }
            return numeral + ns.substring(with: match.range(at: 2)) + followingWord
        }
    }

    /// Other languages: only integers, and space-grouped ones as one number; a "." or "," number stays as written.
    private static func normalizingPlainIntegers(_ text: String, locale: Locale) -> String {
        let pattern = #"(?<![\d.,\p{L}-])(?:(\d{1,3}(?:[ \u00A0\u202F]\d{3})+)(?![ \u00A0\u202F]\d)|(\d+))(?![.,]?\d)"#
        return finish(replaceMatches(pattern: pattern, in: text) { match, ns in
            let grouped = match.range(at: 1)
            let raw = grouped.location != NSNotFound ? ns.substring(with: grouped) : ns.substring(with: match.range(at: 2))
            guard let value = Int(raw.filter(\.isNumber)) else { return nil }
            return spellOut(NSNumber(value: value), locale: locale)
        })
    }

    // MARK: - Stripping

    private static let nonSpeechParentheticals: Set<String> = [
        "laughs", "laughing", "laugh", "laughter", "chuckles", "chuckling",
        "sighs", "sigh", "coughs", "cough", "applause", "clapping", "pause", "silence",
        "ride", "ridendo", "risata", "risate", "applausi", "sospira", "tossisce", "silenzio", "pausa",
        "risas", "risa", "aplausos", "aplauso", "música", "silencio", "suspira", "tose", "ríe",
        "lacht", "lachen", "gelächter", "applaus", "musik", "stille", "seufzt", "hustet",
        "rires", "rire", "applaudissements", "musique", "soupire", "tousse", "rit",
        "risos", "riso", "silêncio", "tosse", "ri",
    ]

    private static let bracketSoundWords: Set<String> = [
        "music", "applause", "laughter", "laughs", "laughing", "silence", "inaudible", "unintelligible",
        "indistinct", "crosstalk", "noise", "sighs", "sigh", "coughs", "cough", "cheering", "beep", "static",
        "chatter", "musica", "applausi", "applauso", "risate", "risata", "silenzio", "incomprensibile",
        "rumore", "tosse", "sospiro",
        "música", "aplausos", "risas", "silencio", "ininteligible", "ruido", "tos", "suspiro",
        "musik", "applaus", "lacht", "gelächter", "stille", "unverständlich", "geräusch", "husten", "seufzen",
        "musique", "applaudissements", "rires", "rire", "inaudible", "bruit", "toux", "soupir",
        "risos", "silêncio", "inaudível", "ruído", "suspiro",
    ]

    private static func looksLikeMarker(_ content: String) -> Bool {
        let words = content.split(whereSeparator: { $0.isWhitespace || $0 == "_" })
        if words.count <= 1 { return true }
        let letters = content.filter(\.isLetter)
        if letters.isEmpty { return true }
        let cased = letters.filter(\.isCased)
        if !cased.isEmpty, !cased.contains(where: \.isLowercase) { return true }
        return words.contains { word in
            bracketSoundWords.contains(word.lowercased().trimmingCharacters(in: .punctuationCharacters))
        }
    }

    private static let urlWrapperPairs: [(open: String, close: String)] = [
        ("(", ")"), ("[", "]"), ("<", ">"), ("\"", "\""),
    ]

    private static let urlTrailingPunctuation = CharacterSet(charactersIn: ".,;:!?)]}\"'")

    private static func strippingNonSpeech(_ text: String) -> String {
        var result = strippingURLs(text)
        result = String(result.filter { character in
            let isEmoji = character.unicodeScalars.contains { $0.properties.isEmojiPresentation }
                || character.unicodeScalars.last?.value == 0x20E3
            return !isEmoji
        })
        var previous: String
        repeat {
            previous = result
            result = replaceMatches(pattern: "\\[([^\\[\\]]*)\\]", in: result) { match, ns in
                let content = ns.substring(with: match.range(at: 1))
                return looksLikeMarker(content) ? "" : content
            }
        } while result != previous
        result = replaceMatches(pattern: "\\(([^()]*)\\)", options: [.caseInsensitive], in: result) { match, ns in
            let content = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces).lowercased()
            return nonSpeechParentheticals.contains(content) ? "" : nil
        }
        return result
    }

    /// A URL disappears with the space before it, so "visit www.example.com." reads "visit.". A wrapped one
    /// (`() [] <> ""`) takes its wrapper along; an unwrapped one keeps the sentence punctuation that follows it
    /// (the greedy match swallows it, so the transform hands it back as the replacement).
    private static func strippingURLs(_ text: String) -> String {
        var result = text
        for (open, close) in urlWrapperPairs {
            let openPattern = NSRegularExpression.escapedPattern(for: open)
            let closePattern = NSRegularExpression.escapedPattern(for: close)
            let excluded = open == close ? "\\s\(openPattern)" : "\\s\(openPattern)\(closePattern)"
            let pattern = "\\s*\(openPattern)(?:https?://|www\\.)[^\(excluded)]+\(closePattern)"
            result = replaceMatches(pattern: pattern, in: result) { _, _ in "" }
        }
        return replaceMatches(pattern: "\\s*(\\bhttps?://\\S+|\\bwww\\.\\S+)", in: result) { match, ns in
            var trimmed = Substring(ns.substring(with: match.range(at: 1)))
            var trailing = ""
            while let last = trimmed.unicodeScalars.last, urlTrailingPunctuation.contains(last) {
                trailing = String(last) + trailing
                trimmed = trimmed.dropLast()
            }
            return trailing.isEmpty ? " " : trailing
        }
    }

    /// Collapses whitespace and drops every Unicode format character (category Cf — soft hyphens from
    /// `NumberFormatter`'s Italian spell-out, zero-width spaces, BOM, …), which a TTS engine would
    /// otherwise tokenize as a stray click or pause. The joiners U+200C and U+200D stay: Persian and Indic words need them.
    private static func finish(_ text: String) -> String {
        let withoutFormatCharacters = String(text.unicodeScalars.filter {
            $0.properties.generalCategory != .format || $0.value == 0x200C || $0.value == 0x200D
        })
        return withoutFormatCharacters.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: - NumberFormatter

    private static func spellOut(_ number: NSNumber, locale: Locale) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .spellOut
        return formatter.string(from: number) ?? number.stringValue
    }

    // MARK: - Regex

    private static let expressions = OSAllocatedUnfairLock<[String: NSRegularExpression]>(initialState: [:])

    private static func expression(_ pattern: String, _ options: NSRegularExpression.Options) -> NSRegularExpression? {
        let key = "\(options.rawValue):\(pattern)"
        if let cached = expressions.withLock({ $0[key] }) { return cached }
        guard let compiled = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        expressions.withLock { $0[key] = compiled }
        return compiled
    }

    /// Right-to-left replacement so an earlier match's range stays valid after a later one is replaced.
    private static func replaceMatches(
        pattern: String,
        options: NSRegularExpression.Options = [],
        in text: String,
        transform: (NSTextCheckingResult, NSString) -> String?
    ) -> String {
        guard let regex = expression(pattern, options) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var result = text
        for match in matches.reversed() {
            guard var replacement = transform(match, ns) else { continue }
            if glues(replacement, to: match.range, in: ns) { replacement += " " }
            result = (result as NSString).replacingCharacters(in: match.range, with: replacement)
        }
        return result
    }

    /// A symbol or digit that became a word must not run into the letter that followed it ("2°posto").
    private static func glues(_ replacement: String, to range: NSRange, in ns: NSString) -> Bool {
        let end = range.location + range.length
        guard end < ns.length, range.length > 0, replacement.last?.isLetter == true,
              ns.substring(with: NSRange(location: end - 1, length: 1)).first?.isLetter == false,
              ns.substring(with: NSRange(location: end, length: 1)).first?.isLetter == true else { return false }
        return true
    }
}
