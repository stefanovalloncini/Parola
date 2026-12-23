import Foundation

/// The number words, weekdays and months of one of the five languages Parola reads facts in.
struct SpokenNumbers: Sendable {
    enum Language: String, CaseIterable, Sendable {
        case en, it, es, fr, de
    }

    /// A number said in words: what it is worth, and whether the words often mean something else, as "one" and "second" do.
    struct Word {
        var value: Double
        var isLoose = false
        /// It counts what comes before it, as "hundred" and "million" do.
        var isMultiplier = false
    }

    let language: Language

    /// The number that starts at `index` of `words`, across the words that belong to it, and how many it took. `joined` tells whether a word
    /// follows the one before it with nothing but a space or a hyphen between.
    func number(in words: [String], at index: Int, joined: (Int) -> Bool) -> (value: Double, count: Int, isLoose: Bool)? {
        guard let first = word(words[index]) else { return nil }
        var total = first.value >= 1000 ? first.value - first.value.truncatingRemainder(dividingBy: 1000) : 0
        var group = first.value - total
        var count = 1
        while index + count < words.count, joined(index + count) {
            var next = index + count
            if isLink(words[next], after: total + group), next + 1 < words.count, joined(next + 1), let after = word(words[next + 1]), !after.isMultiplier {
                next += 1
            }
            guard let word = word(words[next]) else { break }
            if word.isMultiplier, word.value == 100 {
                guard group < 100, group > 0 || language == .fr else { break }
                group = max(group, 1) * 100
            } else if word.isMultiplier {
                guard group > 0, total.truncatingRemainder(dividingBy: word.value * 1000) == 0 else { break }
                total += group * word.value
                group = 0
            } else if word.value >= 1000 {
                guard group == 0, total.truncatingRemainder(dividingBy: 1_000_000) == 0 else { break }
                group = word.value.truncatingRemainder(dividingBy: 1000)
                total += word.value - group
            } else if fits(word.value, into: group, over: total) {
                group = joinedValue(group, word.value)
            } else {
                break
            }
            count = next - index + 1
        }
        // "Thanks a million", "mille grazie".
        let isBareThousand = count == 1 && [1000, 1_000_000, 1_000_000_000].contains(first.value)
        return (total + group, count, count == 1 && (first.isLoose || isBareThousand))
    }

    /// "Quatre-vingts" is four twenties.
    private func joinedValue(_ group: Double, _ value: Double) -> Double {
        language == .fr && group.truncatingRemainder(dividingBy: 100) == 4 && value == 20 ? group + 76 : group + value
    }

    /// Whether `value` goes into the empty places of what was said before it: 3 into 20, 45 into 300, not 5 into 12.
    private func fits(_ value: Double, into group: Double, over total: Double) -> Bool {
        guard value >= 1, value < 1000 else { return false }
        if group == 0 { return total > 0 }
        let tens = group.truncatingRemainder(dividingBy: 100)
        if language == .fr {
            if tens == 4, value == 20 { return true }
            if tens == 10 { return (7...9).contains(value) }
            if tens == 60 || tens == 80 { return value < 20 }
        }
        if tens == 0 { return value < 100 }
        return tens >= 20 && tens.truncatingRemainder(dividingBy: 10) == 0 && value < 10
    }

    private func isLink(_ word: String, after value: Double) -> Bool {
        let tens = value.truncatingRemainder(dividingBy: 100)
        return switch language {
        case .en: word == "and" && tens == 0
        case .it: word == "e" && tens == 0
        case .es: word == "y" && tens >= 30 && tens.truncatingRemainder(dividingBy: 10) == 0
        case .fr: word == "et" && (20...70).contains(tens) && tens.truncatingRemainder(dividingBy: 10) == 0
        case .de: word == "und" && tens == 0
        }
    }

    /// What a number of digits or words is worth; nil for anything else.
    static func value(of text: String, in language: String?) -> Double? {
        if let value = Double(text) { return value }
        guard let language = language.flatMap(Language.init(rawValue:)) else { return nil }
        let words = StatedFacts.folded(text).split { !$0.isLetter }.map(String.init)
        guard !words.isEmpty, let number = SpokenNumbers(language: language).number(in: words, at: 0, joined: { _ in true }), number.count == words.count else { return nil }
        return number.value
    }

    // MARK: - One word

    /// What a word is worth, lowercase and without accents; nil when it is no number.
    func word(_ word: String) -> Word? {
        if let known = Self.tables[language]?[word] { return known }
        return switch language {
        case .en: nil
        case .es: nil
        case .fr: ordinal(word, endings: ["iemes", "ieme"], restoring: ["", "e", "s"], respelled: ["cinqu": "cinq", "neuv": "neuf"])
        case .it: italian(word).map { Word(value: Double($0)) }
            ?? ordinal(word, endings: ["esimo", "esima", "esimi", "esime"], restoring: ["", "i", "a", "e", "o", "uno", "la"], respelled: [:])
        case .de: german(word)
        }
    }

    private func ordinal(_ word: String, endings: [String], restoring: [String], respelled: [String: String]) -> Word? {
        guard let ending = endings.first(where: { word.hasSuffix($0) && word.count > $0.count + 2 }) else { return nil }
        let stem = String(word.dropLast(ending.count))
        let candidates = [respelled[stem]].compactMap { $0 } + restoring.map { stem + $0 }
        for candidate in candidates {
            if let known = Self.tables[language]?[candidate] { return Word(value: known.value) }
            if language == .it, let value = italian(candidate) { return Word(value: Double(value)) }
        }
        return nil
    }

    /// Italian writes a number as one word: milleduecento, ventotto.
    private func italian(_ word: String) -> Int? {
        if let small = Self.italianSmall[word] { return small }
        if let split = word.range(of: "mila"), split.lowerBound > word.startIndex {
            return italianBelowThousand(word[..<split.lowerBound]).flatMap { left in
                italianRest(word[split.upperBound...]).map { left * 1000 + $0 }
            }
        }
        if word.hasPrefix("mille") { return italianRest(word.dropFirst(5)).map { 1000 + $0 } }
        return italianBelowThousand(word[...])
    }

    private func italianRest(_ word: Substring) -> Int? { word.isEmpty ? 0 : italianBelowThousand(word) }

    private func italianBelowThousand(_ word: Substring) -> Int? {
        if let small = Self.italianSmall[String(word)] { return small }
        if let split = word.range(of: "cent") {
            let left = word[..<split.lowerBound]
            let hundreds = left.isEmpty ? 1 : Self.italianSmall[String(left)]
            guard let hundreds, hundreds < 10 else { return nil }
            var rest = word[split.upperBound...]
            if rest.hasPrefix("o"), !rest.hasPrefix("ott") { rest = rest.dropFirst() }
            guard !rest.isEmpty || word.hasSuffix("cento") else { return nil }
            return rest.isEmpty ? hundreds * 100 : italianBelowThousand(rest).flatMap { $0 < 100 ? hundreds * 100 + $0 : nil }
        }
        for (stem, value) in Self.italianTens where word.hasPrefix(stem) {
            let rest = word.dropFirst(stem.count)
            let unit = Self.italianSmall[String(rest)] ?? rest.first.flatMap { "ia".contains($0) ? Self.italianSmall[String(rest.dropFirst())] : nil }
            if let unit, (1...9).contains(unit) { return value + unit }
        }
        return nil
    }

    private static let italianTens = [
        ("vent", 20), ("trent", 30), ("quarant", 40), ("cinquant", 50), ("sessant", 60), ("settant", 70), ("ottant", 80), ("novant", 90),
    ]
    private static let italianSmall: [String: Int] = {
        var words = [
            "un": 1, "uno": 1, "due": 2, "tre": 3, "quattro": 4, "cinque": 5, "sei": 6, "sette": 7, "otto": 8, "nove": 9, "dieci": 10,
            "undici": 11, "dodici": 12, "tredici": 13, "quattordici": 14, "quindici": 15, "sedici": 16, "diciassette": 17, "diciotto": 18,
            "diciannove": 19, "venti": 20, "mille": 1000,
        ]
        for (stem, value) in italianTens where value > 20 { words[stem + "a"] = value }
        return words
    }()

    /// German writes a number as one word too, units first: hundertneunundzwanzig. `zwanzigsten` and `dreimal` count as well.
    private func german(_ word: String) -> Word? {
        if let value = germanCardinal(word[...]) { return Word(value: Double(value)) }
        if let age = word.range(of: "jahrig") { return germanCardinal(word[..<age.lowerBound]).map { Word(value: Double($0)) } }
        for ending in ["einhalb", "mal"] where word.hasSuffix(ending) {
            guard let value = germanCardinal(word.dropLast(ending.count)) else { continue }
            return Word(value: Double(value) + (ending == "einhalb" ? 0.5 : 0), isLoose: value == 1)
        }
        for ending in ["sten", "stes", "ster", "stem", "ste", "ten", "tes", "ter", "tem", "te"] where word.hasSuffix(ending) {
            guard let value = germanCardinal(word.dropLast(ending.count)), ending.hasPrefix("s") == (value % 100 >= 20 || value % 100 == 0) else { continue }
            return Word(value: Double(value))
        }
        return nil
    }

    private func germanCardinal(_ word: Substring) -> Int? {
        guard !word.isEmpty else { return nil }
        if let small = Self.germanSmall[String(word)] { return small }
        if let split = word.range(of: "tausend") {
            let left = word[..<split.lowerBound], right = germanTail(word[split.upperBound...])
            guard let thousands = left.isEmpty ? 1 : germanCardinal(left), let rest = right.isEmpty ? 0 : germanCardinal(right) else { return nil }
            return thousands < 1000 && rest < 1000 ? thousands * 1000 + rest : nil
        }
        if let split = word.range(of: "hundert") {
            let left = word[..<split.lowerBound], right = germanTail(word[split.upperBound...])
            guard let hundreds = left.isEmpty ? 1 : Self.germanSmall[String(left)], let rest = right.isEmpty ? 0 : germanCardinal(right) else { return nil }
            return hundreds < 20 && rest < 100 ? hundreds * 100 + rest : nil
        }
        if let split = word.range(of: "und", options: .backwards), let unit = Self.germanSmall[String(word[..<split.lowerBound])],
           let tens = Self.germanSmall[String(word[split.upperBound...])], (1...9).contains(unit), tens >= 20 {
            return tens + unit
        }
        return nil
    }

    /// "hundertundeins" says the same as "hunderteins".
    private func germanTail(_ word: Substring) -> Substring { word.hasPrefix("und") ? word.dropFirst(3) : word }

    private static let germanSmall: [String: Int] = [
        "ein": 1, "eins": 1, "zwei": 2, "zwo": 2, "drei": 3, "vier": 4, "funf": 5, "sechs": 6, "sieben": 7, "acht": 8, "neun": 9, "zehn": 10,
        "elf": 11, "zwolf": 12, "dreizehn": 13, "vierzehn": 14, "funfzehn": 15, "sechzehn": 16, "siebzehn": 17, "achtzehn": 18, "neunzehn": 19,
        "zwanzig": 20, "dreissig": 30, "vierzig": 40, "funfzig": 50, "sechzig": 60, "siebzig": 70, "achtzig": 80, "neunzig": 90,
    ]

    // MARK: - Tables

    private static func table(
        _ counted: [String: Double], loose: [String: Double], multipliers: [String: Double]
    ) -> [String: Word] {
        var table = counted.mapValues { Word(value: $0) }
        table.merge(loose.mapValues { Word(value: $0, isLoose: true) }) { $1 }
        table.merge(multipliers.mapValues { Word(value: $0, isMultiplier: true) }) { $1 }
        return table
    }

    private static let tables: [Language: [String: Word]] = [
        .en: table(
            [
                "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
                "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20,
                "thirty": 30, "forty": 40, "fourty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90, "twice": 2, "thrice": 3,
                "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10, "eleventh": 11, "twelfth": 12,
                "thirteenth": 13, "fourteenth": 14, "fifteenth": 15, "sixteenth": 16, "seventeenth": 17, "eighteenth": 18, "nineteenth": 19,
                "twentieth": 20, "thirtieth": 30, "fortieth": 40, "fiftieth": 50,
            ],
            loose: [
                "zero": 0, "one": 1, "once": 1, "first": 1, "second": 2, "third": 3, "both": 2, "couple": 2, "pair": 2, "dozen": 12, "fortnight": 14,
                "firstly": 1, "secondly": 2, "thirdly": 3, "twenties": 20, "thirties": 30, "forties": 40, "fifties": 50, "sixties": 60,
                "seventies": 70, "eighties": 80, "nineties": 90,
            ],
            multipliers: ["hundred": 100, "thousand": 1000, "million": 1_000_000, "billion": 1_000_000_000]
        ),
        .it: table(
            [
                "terzo": 3, "terza": 3, "quinto": 5, "quinta": 5, "sesto": 6, "sesta": 6, "settimo": 7, "settima": 7, "ottavo": 8, "ottava": 8,
                "nono": 9, "nona": 9, "decimo": 10, "decima": 10,
            ],
            loose: [
                "zero": 0, "un": 1, "uno": 1, "una": 1, "primo": 1, "prima": 1, "secondo": 2, "seconda": 2, "entrambi": 2, "entrambe": 2, "paio": 2,
                "coppia": 2, "sei": 6, "quarto": 4, "quarta": 4, "decina": 10, "dozzina": 12, "quindicina": 15, "ventina": 20, "trentina": 30,
                "centinaio": 100, "migliaio": 1000,
            ],
            multipliers: ["mila": 1000, "milione": 1_000_000, "milioni": 1_000_000, "miliardo": 1_000_000_000, "miliardi": 1_000_000_000]
        ),
        .es: table(
            [
                "dos": 2, "tres": 3, "cuatro": 4, "cinco": 5, "seis": 6, "siete": 7, "ocho": 8, "nueve": 9, "diez": 10, "once": 11, "doce": 12,
                "trece": 13, "catorce": 14, "quince": 15, "dieciseis": 16, "diecisiete": 17, "dieciocho": 18, "diecinueve": 19, "veinte": 20,
                "veintiun": 21, "veintiuno": 21, "veintiuna": 21, "veintidos": 22, "veintitres": 23, "veinticuatro": 24, "veinticinco": 25,
                "veintiseis": 26, "veintisiete": 27, "veintiocho": 28, "veintinueve": 29, "treinta": 30, "cuarenta": 40, "cincuenta": 50,
                "sesenta": 60, "setenta": 70, "ochenta": 80, "noventa": 90, "cien": 100, "ciento": 100, "doscientos": 200, "doscientas": 200,
                "trescientos": 300, "trescientas": 300, "cuatrocientos": 400, "cuatrocientas": 400, "quinientos": 500, "quinientas": 500,
                "seiscientos": 600, "seiscientas": 600, "setecientos": 700, "setecientas": 700, "ochocientos": 800, "ochocientas": 800,
                "novecientos": 900, "novecientas": 900, "tercero": 3, "tercer": 3, "tercera": 3, "quinto": 5, "quinta": 5, "sexto": 6, "sexta": 6,
                "septimo": 7, "septima": 7, "octavo": 8, "octava": 8, "noveno": 9, "novena": 9, "decimo": 10, "decima": 10, "undecimo": 11, "duodecimo": 12, "vigesimo": 20,
            ],
            loose: [
                "cero": 0, "un": 1, "uno": 1, "una": 1, "primero": 1, "primer": 1, "primera": 1, "segundo": 2, "segunda": 2, "ambos": 2, "ambas": 2,
                "par": 2, "cuarto": 4, "cuarta": 4, "decena": 10, "docena": 12, "quincena": 15, "veintena": 20, "centenar": 100,
            ],
            multipliers: ["mil": 1000, "millon": 1_000_000, "millones": 1_000_000]
        ),
        .fr: table(
            [
                "deux": 2, "trois": 3, "quatre": 4, "cinq": 5, "six": 6, "sept": 7, "huit": 8, "dix": 10, "onze": 11, "douze": 12, "treize": 13,
                "quatorze": 14, "quinze": 15, "seize": 16, "vingt": 20, "vingts": 20, "trente": 30, "quarante": 40, "cinquante": 50, "soixante": 60,
                "septante": 70, "huitante": 80, "octante": 80, "nonante": 90,
            ],
            loose: [
                "zero": 0, "un": 1, "une": 1, "premier": 1, "premiere": 1, "second": 2, "seconde": 2, "neuf": 9, "paire": 2, "dizaine": 10,
                "douzaine": 12, "quinzaine": 15, "vingtaine": 20, "trentaine": 30, "centaine": 100, "millier": 1000,
            ],
            multipliers: ["cent": 100, "cents": 100, "mille": 1000, "million": 1_000_000, "millions": 1_000_000, "milliard": 1_000_000_000, "milliards": 1_000_000_000]
        ),
        .de: table(
            ["siebte": 7, "siebten": 7, "siebter": 7, "dritte": 3, "dritten": 3, "dritter": 3, "drittes": 3, "achter": 8, "achtes": 8, "anderthalb": 1.5],
            loose: [
                "null": 0, "ein": 1, "eins": 1, "eine": 1, "einen": 1, "einem": 1, "einer": 1, "eines": 1, "einmal": 1, "erste": 1, "ersten": 1,
                "erster": 1, "erstes": 1, "zweite": 2, "zweiten": 2, "zweiter": 2, "zweites": 2, "beide": 2, "beiden": 2, "beides": 2, "beider": 2,
                "achte": 8, "achten": 8, "dutzend": 12, "erstens": 1, "zweitens": 2, "drittens": 3, "viertens": 4,
                "zweit": 2, "dritt": 3, "viert": 4, "funft": 5,
            ],
            multipliers: ["hundert": 100, "tausend": 1000, "million": 1_000_000, "millionen": 1_000_000, "milliarde": 1_000_000_000, "milliarden": 1_000_000_000]
        ),
    ]

    /// The denominator a word such as "thirds" or "Drittel" stands for.
    func share(_ word: String) -> Double? { Self.shares[language]?[word] }

    private static let shares: [Language: [String: Double]] = [
        .en: ["thirds": 3, "quarter": 4, "quarters": 4, "fifths": 5, "tenths": 10],
        .it: ["terzi": 3, "quarto": 4, "quarti": 4, "quinti": 5, "decimi": 10],
        .es: ["tercio": 3, "tercios": 3, "cuarto": 4, "cuartos": 4, "quintos": 5],
        .fr: ["tiers": 3, "quart": 4, "quarts": 4, "cinquiemes": 5],
        .de: ["drittel": 3, "viertel": 4, "funftel": 5, "zehntel": 10],
    ]

    // MARK: - Days, months and what an amount is in

    /// Monday is 1.
    func weekday(_ word: String) -> Int? {
        let names = Self.weekdays[language] ?? []
        if let index = names.firstIndex(of: word) { return index + 1 }
        if language == .de, word == "sonnabend" { return 6 }
        // "Mondays", "montags".
        guard language == .en || language == .de || language == .fr || language == .es, word.hasSuffix("s") else { return nil }
        return names.firstIndex(of: String(word.dropLast())).map { $0 + 1 }
    }

    func month(_ word: String) -> Int? {
        if language == .es, word == "setiembre" { return 9 }
        if language == .de, word == "janner" { return 1 }
        return Self.months[language]?.firstIndex(of: word).map { $0 + 1 }
    }

    private static let weekdays: [Language: [String]] = [
        .en: ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"],
        .it: ["lunedi", "martedi", "mercoledi", "giovedi", "venerdi", "sabato", "domenica"],
        .es: ["lunes", "martes", "miercoles", "jueves", "viernes", "sabado", "domingo"],
        .fr: ["lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche"],
        .de: ["montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag"],
    ]
    private static let months: [Language: [String]] = [
        .en: ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"],
        .it: ["gennaio", "febbraio", "marzo", "aprile", "maggio", "giugno", "luglio", "agosto", "settembre", "ottobre", "novembre", "dicembre"],
        .es: ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"],
        .fr: ["janvier", "fevrier", "mars", "avril", "mai", "juin", "juillet", "aout", "septembre", "octobre", "novembre", "decembre"],
        .de: ["januar", "februar", "marz", "april", "mai", "juni", "juli", "august", "september", "oktober", "november", "dezember"],
    ]

    /// "€", "euro" and "EUR" are one unit, whatever the language.
    static func unit(_ word: String) -> (name: String, isLoose: Bool)? {
        units.first { $0.words.contains(word) }.map { ($0.name, $0.looseWords.contains(word)) }
    }

    private static let units: [(name: String, words: Set<String>, looseWords: Set<String>)] = [
        ("EUR", ["€", "eur", "euro", "euros"], []),
        ("USD", ["$", "usd", "dollar", "dollars", "dollaro", "dollari", "dolar", "dolares", "bucks", "buck"], ["buck", "bucks"]),
        // A pound is a weight too.
        ("GBP", ["£", "gbp", "pound", "pounds", "quid", "sterlina", "sterline", "libra", "libras", "livre", "livres", "pfund"],
         ["pound", "pounds", "quid", "libra", "libras", "livre", "livres", "pfund"]),
        ("%", ["%", "percent", "percento", "prozent"], []),
    ]
}
