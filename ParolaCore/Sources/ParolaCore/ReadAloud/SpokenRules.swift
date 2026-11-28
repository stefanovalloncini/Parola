import Foundation

/// How one of the six languages writes and says numbers: separators, signs and money, one and two, times, dates and ordinals.
struct SpokenRules: Sendable {
    enum Language: String, Sendable, CaseIterable {
        case en, it, es, de, fr, pt
    }

    enum Currency: Sendable {
        case dollar, euro, pound, real
    }

    let language: Language
    let locale: Locale
    let months: [String]

    private static let table: [Language: SpokenRules] = Dictionary(uniqueKeysWithValues: Language.allCases.compactMap { language in
        SpokenRules(language).map { (language, $0) }
    })

    static func rules(for code: String) -> SpokenRules? {
        Language(rawValue: code).flatMap { table[$0] }
    }

    private init?(_ language: Language) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language == .en ? "en_US" : language == .it ? "it_IT" : language.rawValue)
        guard let months = formatter.standaloneMonthSymbols, months.count == 12 else { return nil }
        self.language = language
        self.locale = formatter.locale
        self.months = months
    }

    // MARK: - Writing numbers

    var decimalMark: Character { language == .en ? "." : "," }

    var groupingMarks: String {
        switch language {
        case .en: ","
        case .fr: " \u{00A0}\u{202F}"
        default: "."
        }
    }

    var usesDottedGrouping: Bool { language != .en && language != .fr }

    /// One number as the language writes it, without capture groups: a run in its grouping shape, or plain digits with a decimal part.
    var numberPattern: String {
        switch language {
        case .en: #"\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d+(?:\.\d+)?"#
        case .fr: #"\d{1,3}(?:[   ]\d{3})+(?:,\d+)?(?![   ]\d)|\d+(?:,\d+)?"#
        default: #"\d{1,3}(?:\.\d{3})+(?:,\d+)?|\d+(?:,\d+)?"#
        }
    }

    func isGroupedDottedShape(_ raw: String) -> Bool {
        usesDottedGrouping && raw.range(of: #"^\d{1,3}(\.\d{3})+$"#, options: .regularExpression) != nil
    }

    func components(of raw: String) -> (whole: String, fraction: String?) {
        let cleaned = raw.filter { !groupingMarks.contains($0) }
        guard let mark = cleaned.firstIndex(of: decimalMark) else { return (cleaned, nil) }
        return (String(cleaned[..<mark]), String(cleaned[cleaned.index(after: mark)...]))
    }

    // MARK: - Words

    var pointWord: String {
        switch language {
        case .en: "point"
        case .it: "virgola"
        case .es: "coma"
        case .de: "Komma"
        case .fr: "virgule"
        case .pt: "vírgula"
        }
    }

    var versionWord: String {
        switch language {
        case .en, .fr: "point"
        case .it, .es: "punto"
        case .de: "Punkt"
        case .pt: "ponto"
        }
    }

    var minusWord: String {
        switch language {
        case .en, .de: "minus"
        case .it: "meno"
        case .es, .pt: "menos"
        case .fr: "moins"
        }
    }

    var percentWord: String {
        switch language {
        case .en: "percent"
        case .it: "per cento"
        case .es: "por ciento"
        case .de: "Prozent"
        case .fr: "pour cent"
        case .pt: "por cento"
        }
    }

    var rangeWord: String {
        switch language {
        case .en: "to"
        case .it, .es, .pt: "a"
        case .de: "bis"
        case .fr: "à"
        }
    }

    func degreeWord(plural: Bool) -> String {
        switch language {
        case .en: plural ? "degrees" : "degree"
        case .it: plural ? "gradi" : "grado"
        case .es: plural ? "grados" : "grado"
        case .de: "Grad"
        case .fr: plural ? "degrés" : "degré"
        case .pt: plural ? "graus" : "grau"
        }
    }

    var abbreviations: [(String, String)] {
        switch language {
        case .en:
            [("Dr.", "Doctor"), ("Mr.", "Mister"), ("Mrs.", "Missus"), ("e.g.", "for example"), ("etc.", "et cetera"), ("vs.", "versus")]
        case .it:
            [("es.", "per esempio")]
        default:
            []
        }
    }

    /// "3/4" as the language says it, for a part of a whole up to tenths; nil for anything else, or another language.
    func fraction(_ numerator: Int, over denominator: Int) -> String? {
        guard (1..<denominator).contains(numerator) else { return nil }
        let names: [Int: (one: String, many: String)]
        switch language {
        case .en:
            names = [
                2: ("half", "halves"), 3: ("third", "thirds"), 4: ("quarter", "quarters"), 5: ("fifth", "fifths"),
                6: ("sixth", "sixths"), 7: ("seventh", "sevenths"), 8: ("eighth", "eighths"), 9: ("ninth", "ninths"),
                10: ("tenth", "tenths"),
            ]
        case .it:
            names = [
                2: ("mezzo", "mezzi"), 3: ("terzo", "terzi"), 4: ("quarto", "quarti"), 5: ("quinto", "quinti"),
                6: ("sesto", "sesti"), 7: ("settimo", "settimi"), 8: ("ottavo", "ottavi"), 9: ("nono", "noni"),
                10: ("decimo", "decimi"),
            ]
        default:
            return nil
        }
        guard let name = names[denominator] else { return nil }
        guard numerator > 1 else { return (language == .it ? "un" : "one") + " " + name.one }
        return cardinal(numerator) + " " + name.many
    }

    // MARK: - Numerals

    func cardinal(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .spellOut
        let words = formatter.string(from: NSNumber(value: value)) ?? String(value)
        return words.replacingOccurrences(of: "\u{00AD}", with: "")
    }

    func spellDigits(_ digits: String) -> String {
        digits.compactMap { $0.wholeNumberValue.map(cardinal) }.joined(separator: " ")
    }

    /// A number as the language writes it, read aloud: the whole part as a numeral, a fraction digit by digit, zeros kept.
    func spell(_ raw: String, noun: String? = nil) -> String? {
        let parts = components(of: raw)
        guard let whole = Int(parts.whole) else { return nil }
        guard let fraction = parts.fraction, !fraction.isEmpty else { return numeral(whole, noun: noun) }
        return numeral(whole) + " " + pointWord + " " + spellDigits(fraction)
    }

    /// The cardinal for `value`, in the form the noun after it asks for: "un euro", "veintiún euros", "ein Euro", "una hora".
    func numeral(_ value: Int, noun: String? = nil, feminine: Bool = false) -> String {
        let words = cardinal(value)
        if feminine { return femininised(words) }
        guard let noun = noun?.lowercased() else { return words }
        switch language {
        case .it:
            return value == 1 && Self.italianMasculine.contains(noun) ? "un" : words
        case .es:
            if Self.spanishMasculine.contains(noun) { return Self.spanishApocope(words) }
            return Self.spanishFeminine.contains(noun) ? femininised(words) : words
        case .de:
            if Self.germanMasculine.contains(noun) { return words.hasSuffix("eins") ? String(words.dropLast()) : words }
            return Self.germanFeminine.contains(noun) ? femininised(words) : words
        case .fr:
            return Self.frenchFeminine.contains(noun) ? femininised(words) : words
        case .pt:
            return Self.portugueseFeminine.contains(noun) ? femininised(words) : words
        case .en:
            return words
        }
    }

    private func femininised(_ words: String) -> String {
        switch language {
        case .es:
            return words.hasSuffix("uno") ? String(words.dropLast(3)) + "una" : words
        case .fr:
            guard words == "un" || words.hasSuffix(" un") || words.hasSuffix("-un") else { return words }
            return words + "e"
        case .pt:
            if words == "um" || words.hasSuffix(" um") { return words + "a" }
            if words == "dois" || words.hasSuffix(" dois") { return String(words.dropLast(4)) + "duas" }
            return words
        case .de:
            return words.hasSuffix("eins") ? String(words.dropLast()) + "e" : words
        default:
            return words
        }
    }

    private static let italianMasculine: Set<String> = [
        "euro", "dollaro", "dollari", "minuto", "secondo", "giorno", "anno", "mese",
    ]
    private static let spanishMasculine: Set<String> = [
        "euro", "euros", "dólar", "dólares", "minuto", "minutos", "segundo", "segundos", "día", "días", "año", "años",
        "mes", "meses", "centavo", "centavos", "peso", "pesos",
    ]
    private static let spanishFeminine: Set<String> = ["hora", "horas", "semana", "semanas", "vez", "veces", "libra", "libras"]
    private static let germanMasculine: Set<String> = [
        "euro", "dollar", "cent", "prozent", "uhr", "pfund", "tag", "monat", "jahr", "mal", "grad",
    ]
    private static let germanFeminine: Set<String> = ["minute", "sekunde", "stunde", "woche", "million", "milliarde"]
    private static let frenchFeminine: Set<String> = [
        "heure", "heures", "minute", "minutes", "seconde", "secondes", "semaine", "semaines", "fois", "livre", "livres",
    ]
    private static let portugueseFeminine: Set<String> = [
        "hora", "horas", "semana", "semanas", "vez", "vezes", "libra", "libras",
    ]

    private static func spanishApocope(_ words: String) -> String {
        if words.hasSuffix("veintiuno") { return String(words.dropLast(9)) + "veintiún" }
        return words.hasSuffix("uno") ? String(words.dropLast(3)) + "un" : words
    }

    // MARK: - Money

    var symbolPattern: String { language == .pt ? #"R\$|[$€£]"# : #"[$€£]"# }

    func currency(forSymbol symbol: String) -> Currency {
        switch symbol {
        case "€": .euro
        case "£": .pound
        case "R$": .real
        default: .dollar
        }
    }

    var currencyWordPattern: String {
        switch language {
        case .en: "dollars?|euros?"
        case .it: "dollari|dollaro|euro"
        case .es: "dólares|dólar|euros?"
        case .de: "Dollar|Euro"
        case .fr: "dollars?|euros?"
        case .pt: "dólares|dólar|euros?|reais|real"
        }
    }

    func currency(forWord word: String) -> Currency {
        let lowered = word.lowercased()
        if lowered.hasPrefix("eur") { return .euro }
        if lowered.hasPrefix("rea") { return .real }
        return .dollar
    }

    func currencyName(_ currency: Currency, plural: Bool) -> String {
        let names: (String, String)
        switch (language, currency) {
        case (.en, .dollar): names = ("dollar", "dollars")
        case (.en, .euro): names = ("euro", "euros")
        case (.en, .pound): names = ("pound", "pounds")
        case (.en, .real): names = ("real", "reais")
        case (.it, .dollar): names = ("dollaro", "dollari")
        case (.it, .euro): names = ("euro", "euro")
        case (.it, .pound): names = ("sterlina", "sterline")
        case (.it, .real): names = ("real", "real")
        case (.es, .dollar): names = ("dólar", "dólares")
        case (.es, .euro): names = ("euro", "euros")
        case (.es, .pound): names = ("libra", "libras")
        case (.es, .real): names = ("real", "reales")
        case (.de, .dollar): names = ("Dollar", "Dollar")
        case (.de, .euro): names = ("Euro", "Euro")
        case (.de, .pound): names = ("Pfund", "Pfund")
        case (.de, .real): names = ("Real", "Real")
        case (.fr, .dollar): names = ("dollar", "dollars")
        case (.fr, .euro): names = ("euro", "euros")
        case (.fr, .pound): names = ("livre sterling", "livres sterling")
        case (.fr, .real): names = ("real", "réals")
        case (.pt, .dollar): names = ("dólar", "dólares")
        case (.pt, .euro): names = ("euro", "euros")
        case (.pt, .pound): names = ("libra", "libras")
        case (.pt, .real): names = ("real", "reais")
        }
        return plural ? names.1 : names.0
    }

    var scalePattern: String {
        switch language {
        case .en: "million|billion|trillion"
        case .it: "milioni|milione|miliardi|miliardo"
        case .es: "millones|millón|billones|billón"
        case .de: "Millionen|Million|Milliarden|Milliarde|Billionen|Billion"
        case .fr: "millions|million|milliards|milliard"
        case .pt: "milhões|milhão|bilhões|bilhão"
        }
    }

    /// The "of" between a scale word and the currency that follows it: "milioni di euro", "millions d'euros", "Millionen Euro".
    func joiner(before unit: String) -> String {
        switch language {
        case .en, .de: " "
        case .it: " di "
        case .es, .pt: " de "
        case .fr: unit.first.map { "aeiouyéèh".contains($0) } == true ? " d'" : " de "
        }
    }

    /// An amount in a currency: whole amounts, cents after a fraction of one or two digits, a scale word before the currency.
    func money(_ raw: String, scale: String?, currency: Currency) -> String? {
        let parts = components(of: raw)
        guard let whole = Int(parts.whole) else { return nil }
        if let scale {
            guard let amount = spell(raw) else { return nil }
            let unit = currencyName(currency, plural: true)
            return amount + " " + scale + joiner(before: unit) + unit
        }
        guard let fraction = parts.fraction, fraction.contains(where: { $0 != "0" }) else {
            let unit = currencyName(currency, plural: whole != 1)
            return numeral(whole, noun: unit) + " " + unit
        }
        guard fraction.count <= 2, let cents = Int(fraction.count == 1 ? fraction + "0" : fraction) else {
            return spell(raw).map { $0 + " " + currencyName(currency, plural: true) }
        }
        let tail = numeral(cents)
        if whole == 0, language == .en { return tail + " " + englishMinorUnit(currency, plural: cents != 1) }
        let unit = currencyName(currency, plural: whole != 1)
        let head = numeral(whole, noun: unit) + " " + unit
        switch language {
        case .en: return head + " and " + tail + " " + englishMinorUnit(currency, plural: cents != 1)
        case .it, .pt: return head + " e " + tail
        case .es: return head + " con " + tail
        case .de, .fr: return head + " " + tail
        }
    }

    private func englishMinorUnit(_ currency: Currency, plural: Bool) -> String {
        switch currency {
        case .dollar, .euro: plural ? "cents" : "cent"
        case .pound: plural ? "pence" : "penny"
        case .real: plural ? "centavos" : "centavo"
        }
    }

    /// "$2m", "£3.2bn": English writes the scale of an amount as a letter or two after it.
    var scaleAbbreviations: [String: String] {
        language == .en ? ["k": "thousand", "m": "million", "mn": "million", "bn": "billion", "tn": "trillion"] : [:]
    }

    // MARK: - Times

    /// How a written time ends: at a word boundary, or with a word the reading says itself, German "Uhr" or an "h" ("10:30h").
    var clockEndPattern: String {
        switch language {
        case .en: #"\b"#
        case .de: #"(?:\s*Uhr\b|\b)"#
        default: #"(?:\s?[hH]\b|\b)"#
        }
    }

    func time(hour: Int, minute: Int, inRange: Bool = false, meridiem: String? = nil) -> String {
        let minuteWords = cardinal(minute)
        switch language {
        case .en:
            let spoken = minute < 10 ? "oh " + minuteWords : minuteWords
            let hourWords = cardinal(hour)
            if let meridiem {
                return (minute == 0 ? hourWords : hourWords + " " + spoken) + " " + meridiem
            }
            guard minute != 0 else { return inRange ? hourWords : hourWords + " hundred" }
            return hourWords + " " + spoken
        case .it:
            return minute == 0 ? cardinal(hour) : cardinal(hour) + " e " + minuteWords
        case .es:
            let hourWords = numeral(hour, feminine: true)
            return minute == 0 ? hourWords : hourWords + " y " + minuteWords
        case .de:
            return numeral(hour, noun: "uhr") + " Uhr" + (minute == 0 ? "" : " " + minuteWords)
        case .fr:
            return numeral(hour, feminine: true) + (hour <= 1 ? " heure" : " heures") + (minute == 0 ? "" : " " + minuteWords)
        case .pt:
            let hourWords = numeral(hour, feminine: true)
            return minute == 0 ? hourWords : hourWords + " e " + minuteWords
        }
    }

    // MARK: - Dates

    func date(day: Int, month: Int, year: Int, germanEnding: String = "r") -> String {
        let monthName = months[month - 1]
        switch language {
        case .en:
            return "\(monthName) \(englishOrdinal(day)), \(englishYear(year))"
        case .it:
            return "\(day == 1 ? "primo" : cardinal(day)) \(monthName) \(cardinal(year))"
        case .es:
            return "\(cardinal(day)) de \(monthName) de \(cardinal(year))"
        case .de:
            return "\(germanOrdinal(day))\(germanEnding) \(monthName) \(cardinal(year))"
        case .fr:
            return "\(day == 1 ? "premier" : cardinal(day)) \(monthName) \(cardinal(year))"
        case .pt:
            return "\(day == 1 ? "primeiro" : cardinal(day)) de \(monthName) de \(cardinal(year))"
        }
    }

    /// "twenty twenty-six", not "two thousand twenty-six"; the first years of a century read as the number.
    func englishYear(_ year: Int) -> String {
        if year == 2000 { return "two thousand" }
        let high = year / 100
        let low = year % 100
        let highWords = cardinal(high)
        guard low != 0 else { return highWords + " hundred" }
        let lowWords = cardinal(low)
        return low < 10 ? highWords + " oh " + lowWords : highWords + " " + lowWords
    }

    // MARK: - Ordinals

    /// `NumberFormatter`'s `.ordinal` style only gives digits ("15th"), so the word comes from the cardinal's last word.
    func englishOrdinal(_ value: Int) -> String {
        let words = cardinal(value)
        guard let split = words.lastIndex(where: { $0 == " " || $0 == "-" }) else { return Self.englishOrdinalEnding(words) }
        return words[...split] + Self.englishOrdinalEnding(String(words[words.index(after: split)...]))
    }

    private static func englishOrdinalEnding(_ word: String) -> String {
        let irregulars = ["one": "first", "two": "second", "three": "third", "five": "fifth", "eight": "eighth", "nine": "ninth", "twelve": "twelfth"]
        if let irregular = irregulars[word] { return irregular }
        if word.hasSuffix("y") { return String(word.dropLast()) + "ieth" }
        return word + "th"
    }

    func ordinal(_ value: Int, feminine: Bool) -> String {
        switch language {
        case .en: englishOrdinal(value)
        case .it: italianOrdinal(value, feminine: feminine)
        case .es: iberianOrdinal(value, feminine: feminine, spanish: true)
        case .pt: iberianOrdinal(value, feminine: feminine, spanish: false)
        case .fr: frenchOrdinal(value, feminine: feminine)
        case .de: germanOrdinal(value)
        }
    }

    private func italianOrdinal(_ value: Int, feminine: Bool) -> String {
        let small = ["primo", "secondo", "terzo", "quarto", "quinto", "sesto", "settimo", "ottavo", "nono", "decimo"]
        var word: String
        if (1...10).contains(value) {
            word = small[value - 1]
        } else {
            var stem = cardinal(value).replacingOccurrences(of: "é", with: "e")
            if !stem.hasSuffix("tre"), !stem.hasSuffix("sei") { stem.removeLast() }
            word = stem + "esimo"
        }
        if feminine { word = String(word.dropLast()) + "a" }
        return word
    }

    private func iberianOrdinal(_ value: Int, feminine: Bool, spanish: Bool) -> String {
        let units = spanish
            ? ["primero", "segundo", "tercero", "cuarto", "quinto", "sexto", "séptimo", "octavo", "noveno"]
            : ["primeiro", "segundo", "terceiro", "quarto", "quinto", "sexto", "sétimo", "oitavo", "nono"]
        let tens = spanish
            ? ["décimo", "vigésimo", "trigésimo", "cuadragésimo", "quincuagésimo", "sexagésimo", "septuagésimo", "octogésimo", "nonagésimo"]
            : ["décimo", "vigésimo", "trigésimo", "quadragésimo", "quinquagésimo", "sexagésimo", "septuagésimo", "octogésimo", "nonagésimo"]
        var words: [String]
        switch value {
        case 1...9: words = [units[value - 1]]
        case 10...99:
            if value % 10 == 0 { words = [tens[value / 10 - 1]] }
            else if spanish, value == 11 { words = ["undécimo"] }
            else if spanish, value == 12 { words = ["duodécimo"] }
            else if spanish, value == 18 { words = ["decimoctavo"] }
            else if spanish, value < 20 { words = ["decimo" + units[value - 11]] }
            else { words = [tens[value / 10 - 1], units[value % 10 - 1]] }
        case 100: words = ["centésimo"]
        default: words = [cardinal(value)]
        }
        guard feminine else { return words.joined(separator: " ") }
        return words.map { $0.hasSuffix("o") ? String($0.dropLast()) + "a" : $0 }.joined(separator: " ")
    }

    private func frenchOrdinal(_ value: Int, feminine: Bool) -> String {
        if value == 1 { return feminine ? "première" : "premier" }
        var words = cardinal(value)
        if words.hasSuffix("vingts") || words.hasSuffix("cents") { words.removeLast() }
        if words.hasSuffix("e") {
            words.removeLast()
        } else if words.hasSuffix("cinq") {
            words += "u"
        } else if words.hasSuffix("neuf") {
            words = String(words.dropLast()) + "v"
        }
        return words + "ième"
    }

    /// The ordinal's stem: "siebzehnte"; the caller adds the case ending.
    func germanOrdinal(_ value: Int) -> String {
        let irregulars = [1: "erste", 3: "dritte", 7: "siebte", 8: "achte"]
        if let irregular = irregulars[value] { return irregular }
        return cardinal(value) + (value < 20 ? "te" : "ste")
    }
}
