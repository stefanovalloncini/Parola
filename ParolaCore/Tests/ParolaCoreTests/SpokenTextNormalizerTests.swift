import Foundation
import Testing
@testable import ParolaCore

/// `NumberFormatter.spellOut` spells a decimal's fraction digit by digit ("uno virgola due cinque",
/// not "uno virgola venticinque"); pinned here as produced by macOS 27.2 / Swift 6.4, not hand-written.
/// It also inserts U+00AD (soft hyphen) between the components of a composite Italian number, which
/// the normalizer strips (see the "no Cf character" tests below), so the pinned strings here never
/// contain one.
@Suite("Spoken text normalizer")
struct SpokenTextNormalizerTests {
    // MARK: - Integers and decimals

    @Test("EN integer with a thousands separator spells out the value")
    func englishInteger() {
        #expect(SpokenTextNormalizer.normalize("1,250", language: "en") == "one thousand two hundred fifty")
    }

    @Test("EN decimal spells the fraction digit by digit")
    func englishDecimal() {
        #expect(SpokenTextNormalizer.normalize("3.5", language: "en") == "three point five")
    }

    @Test("IT integer with a thousands separator spells out the value")
    func italianInteger() {
        #expect(SpokenTextNormalizer.normalize("1.250", language: "it") == "milleduecentocinquanta")
    }

    @Test("IT decimal spells the fraction digit by digit")
    func italianDecimal() {
        #expect(SpokenTextNormalizer.normalize("3,5", language: "it") == "tre virgola cinque")
    }

    @Test("EN decimal with a trailing zero keeps it, digit by digit")
    func englishDecimalTrailingZero() {
        #expect(SpokenTextNormalizer.normalize("1.250", language: "en") == "one point two five zero")
    }

    @Test("IT decimal reads each fraction digit on its own, not the combined value")
    func italianDecimalDigitByDigit() {
        #expect(SpokenTextNormalizer.normalize("1,250", language: "it") == "uno virgola due cinque zero")
    }

    // MARK: - Years

    @Test("EN year splits into two two-digit groups")
    func englishYear() {
        #expect(SpokenTextNormalizer.normalize("2026", language: "en") == "twenty twenty-six")
    }

    @Test("IT year reads as the plain spelled-out number")
    func italianYear() {
        #expect(SpokenTextNormalizer.normalize("2026", language: "it") == "duemilaventisei")
    }

    // MARK: - Times

    @Test("EN half past the hour reads as hour then minute")
    func englishTimeHalfPast() {
        #expect(SpokenTextNormalizer.normalize("10:30", language: "en") == "ten thirty")
    }

    @Test("EN single-digit minute reads with oh")
    func englishTimeOhFive() {
        #expect(SpokenTextNormalizer.normalize("9:05", language: "en") == "nine oh five")
    }

    @Test("EN on-the-hour reads as hour hundred")
    func englishTimeOnTheHour() {
        #expect(SpokenTextNormalizer.normalize("14:00", language: "en") == "fourteen hundred")
    }

    @Test("IT half past the hour reads as hour e minute")
    func italianTimeHalfPast() {
        #expect(SpokenTextNormalizer.normalize("10:30", language: "it") == "dieci e trenta")
    }

    @Test("IT single-digit minute reads with e")
    func italianTimeOhFive() {
        #expect(SpokenTextNormalizer.normalize("9:05", language: "it") == "nove e cinque")
    }

    @Test("IT on-the-hour reads as just the hour")
    func italianTimeOnTheHour() {
        #expect(SpokenTextNormalizer.normalize("14:00", language: "it") == "quattordici")
    }

    // MARK: - Dates

    @Test("EN month then day reads the day as an ordinal")
    func englishDateMonthDay() {
        #expect(SpokenTextNormalizer.normalize("March 15", language: "en") == "March fifteenth")
    }

    @Test("EN day then month reorders to month then ordinal day")
    func englishDateDayMonth() {
        #expect(SpokenTextNormalizer.normalize("15 March", language: "en") == "March fifteenth")
    }

    @Test("IT day then month reads the day as a cardinal")
    func italianDateDayMonth() {
        #expect(SpokenTextNormalizer.normalize("15 marzo", language: "it") == "quindici marzo")
    }

    // MARK: - Percent

    @Test("EN percent spells the number and says percent")
    func englishPercent() {
        #expect(SpokenTextNormalizer.normalize("25%", language: "en") == "twenty-five percent")
    }

    @Test("IT percent spells the number and says per cento")
    func italianPercent() {
        #expect(SpokenTextNormalizer.normalize("25%", language: "it") == "venticinque per cento")
    }

    // MARK: - Currency

    @Test("EN dollar sign spells the amount and says dollars")
    func englishCurrencySymbol() {
        #expect(SpokenTextNormalizer.normalize("$1,250", language: "en") == "one thousand two hundred fifty dollars")
    }

    @Test("EN number followed by the word dollars spells the amount")
    func englishCurrencyWord() {
        #expect(SpokenTextNormalizer.normalize("1,250 dollars", language: "en") == "one thousand two hundred fifty dollars")
    }

    @Test("IT euro sign spells the amount and says euro")
    func italianCurrencySymbol() {
        #expect(SpokenTextNormalizer.normalize("€1.250", language: "it") == "milleduecentocinquanta euro")
    }

    @Test("IT number followed by the word euro spells the amount")
    func italianCurrencyWord() {
        #expect(SpokenTextNormalizer.normalize("1.250 euro", language: "it") == "milleduecentocinquanta euro")
    }

    @Test("EN pounds take pence, below one pound too")
    func englishPence() {
        #expect(SpokenTextNormalizer.normalize("£3.20, £0.50, £1.01", language: "en")
            == "three pounds and twenty pence, fifty pence, one pound and one penny")
    }

    @Test("EN a scale letter after an amount reads as the scale word")
    func englishScaleLetters() {
        #expect(SpokenTextNormalizer.normalize("$2m and £3.2bn", language: "en")
            == "two million dollars and three point two billion pounds")
    }

    // MARK: - Abbreviations

    @Test("EN Dr. expands to Doctor")
    func englishAbbreviationDoctor() {
        #expect(SpokenTextNormalizer.normalize("Dr. Smith is here.", language: "en") == "Doctor Smith is here.")
    }

    @Test("EN e.g. expands to for example")
    func englishAbbreviationEg() {
        #expect(SpokenTextNormalizer.normalize("fruit, e.g. apples", language: "en") == "fruit, for example apples")
    }

    @Test("IT Sig. expands to Signor")
    func italianAbbreviationSignor() {
        #expect(SpokenTextNormalizer.normalize("Il Sig. Rossi è arrivato.", language: "it") == "Il Signor Rossi è arrivato.")
    }

    @Test("IT Sig.ra is not truncated by the Sig. rule")
    func italianAbbreviationSignora() {
        #expect(SpokenTextNormalizer.normalize("La Sig.ra Bianchi", language: "it") == "La Signora Bianchi")
    }

    @Test("IT titles expand before a name, pag. before a number, and ecc. keeps a full stop that ends the sentence")
    func italianAbbreviationsByNextWord() {
        #expect(SpokenTextNormalizer.normalize("Il dott. Rossi, la dott.ssa Bianchi, l'avv. Neri, l'ing. Verdi e il prof. Gialli", language: "it")
            == "Il dottor Rossi, la dottoressa Bianchi, l'avvocato Neri, l'ingegner Verdi e il professor Gialli")
        #expect(SpokenTextNormalizer.normalize("Vedi pag. 12, mele e pere ecc. e poi basta", language: "it")
            == "Vedi pagina dodici, mele e pere eccetera e poi basta")
        #expect(SpokenTextNormalizer.normalize("Mele, pere, ecc. Poi parla il prof. Poi basta.", language: "it")
            == "Mele, pere, eccetera. Poi parla il prof. Poi basta.")
    }

    // MARK: - Stripping

    @Test("text with no numbers is returned unchanged")
    func noNumbersUnchanged() {
        #expect(SpokenTextNormalizer.normalize("Hello there, how are you?", language: "en") == "Hello there, how are you?")
    }

    @Test("a URL-only string becomes empty")
    func urlOnlyBecomesEmpty() {
        #expect(SpokenTextNormalizer.normalize("https://example.com/path", language: "en") == "")
    }

    @Test("a bracketed non-speech marker alone becomes empty")
    func bracketedAloneBecomesEmpty() {
        #expect(SpokenTextNormalizer.normalize("[Music]", language: "en") == "")
    }

    @Test("a bracket span is dropped when it is a marker, and keeps its words when it is a phrase", arguments: [
        ("He said [the report] was late.", "He said the report was late."),
        ("It was [Music] again.", "It was again."),
        ("Then [sighs] and left.", "Then and left."),
        ("Then [music playing] and left.", "Then and left."),
        ("Then [inaudible 00:12] and left.", "Then and left."),
        ("Then [MUSIC PLAYING] and left.", "Then and left."),
        ("Then [BLANK_AUDIO] followed.", "Then followed."),
        ("Then [BACKGROUND NOISE] followed.", "Then followed."),
        ("Poi [Applausi] e basta.", "Poi e basta."),
        ("Poi [risate] e basta.", "Poi e basta."),
        ("Then [people laughing] left.", "Then left."),
        ("Then [crowd laughter] left.", "Then left."),
        ("See [note] here.", "See here."),
        ("Item [1] done.", "Item done."),
        ("Item [] done.", "Item done."),
        ("The door [door slams] shut.", "The door door slams shut."),
        ("a [b [c] d] e", "a b d e"),
        ("[[Music]] then talk", "then talk"),
        ("At [00:12 00:15] we met.", "At we met."),
        ("Poi [risate in sala] e basta.", "Poi e basta."),
        ("Then [crowd cheering] left.", "Then left."),
        ("Then [sighs loudly] left.", "Then left."),
        ("Then [music, applause] left.", "Then left."),
        ("Then [a cough] left.", "Then left."),
        ("Then [a sigh] left.", "Then left."),
        ("Then [loud beep] left.", "Then left."),
        ("Then [radio static] left.", "Then left."),
        ("Then [coughs twice] left.", "Then left."),
        ("See [گزارش سالانه] here.", "See گزارش سالانه here."),
        ("See [年度 报告] here.", "See 年度 报告 here."),
        ("See [音楽] here.", "See here."),
        ("See [отчёт за год] here.", "See отчёт за год here."),
        ("[Music] and [the end]", "and the end"),
    ])
    func bracketSpans(input: String, expected: String) {
        #expect(SpokenTextNormalizer.normalize(input, language: "en") == expected)
        #expect(SpokenTextNormalizer.strippingNonSpeechText(input) == expected)
    }

    @Test("a zero-width space and a byte order mark are still dropped")
    func otherFormatCharactersDropped() {
        #expect(SpokenTextNormalizer.strippingNonSpeechText("a\u{200B}b\u{FEFF}c") == "abc")
    }

    @Test("Persian words keep their zero-width non-joiner and joiner")
    func zeroWidthJoinersSurvive() {
        let persian = "می\u{200C}خواهم"
        #expect(SpokenTextNormalizer.strippingNonSpeechText(persian) == persian)
        #expect(SpokenTextNormalizer.normalize(persian, language: "fa") == persian)
        let joined = "a\u{200D}b"
        #expect(SpokenTextNormalizer.strippingNonSpeechText(joined) == joined)
    }

    @Test("an emoji is stripped and whitespace collapses")
    func emojiIsStripped() {
        #expect(SpokenTextNormalizer.normalize("Great news! 🎉 Let's go.", language: "en") == "Great news! Let's go.")
    }

    @Test("a parenthetical non-speech marker is stripped")
    func parentheticalKnownMarkerStripped() {
        #expect(SpokenTextNormalizer.normalize("He said hello (laughs) to everyone.", language: "en") == "He said hello to everyone.")
    }

    @Test("a parenthetical that isn't a known marker is kept")
    func parentheticalUnknownKept() {
        #expect(SpokenTextNormalizer.normalize("The result (final) was good.", language: "en") == "The result (final) was good.")
    }

    // MARK: - Mixed

    @Test("a mixed IT sentence normalizes times, currency and percent, keeping unlisted parentheses")
    func mixedItalianSentence() {
        let input = "Alle 10:30 ho pagato 1.250 euro (25%)."
        let expected = "Alle dieci e trenta ho pagato milleduecentocinquanta euro (venticinque per cento)."
        #expect(SpokenTextNormalizer.normalize(input, language: "it") == expected)
    }

    // MARK: - Other languages

    @Test("a language without rules only strips and spells out plain integers")
    func otherLanguagePlainIntegerOnly() {
        #expect(SpokenTextNormalizer.normalize("Jag har 25 år.", language: "sv") == "Jag har tjugofem år.")
    }

    @Test("a language without rules leaves a decimal untouched")
    func otherLanguageLeavesDecimalAlone() {
        #expect(SpokenTextNormalizer.normalize("Priset är 3,5 kronor.", language: "sv") == "Priset är 3,5 kronor.")
    }

    @Test("a language without rules reads space-grouped digits as one number, never two")
    func otherLanguageReadsGroupedDigitsAsOneNumber() {
        #expect(SpokenTextNormalizer.normalize("2 500", language: "sv") == "tvåtusen femhundra")
        #expect(SpokenTextNormalizer.normalize("2\u{202F}500\u{00A0}000", language: "sv") == "två miljoner femhundratusen")
        #expect(SpokenTextNormalizer.normalize("25 500 men 3", language: "sv") == "tjugofemtusen femhundra men tre")
    }

    // MARK: - C1: no leaked format characters (adversarial — failed on the original code)

    @Test("IT year spelling leaks no soft hyphen")
    func italianYearHasNoSoftHyphen() {
        let result = SpokenTextNormalizer.normalize("2026", language: "it")
        #expect(!result.unicodeScalars.contains(Unicode.Scalar(0x00AD)!))
        #expect(result == "duemilaventisei")
    }

    @Test("no normalized output contains a Unicode format (Cf) character")
    func noOutputContainsFormatCharacters() {
        let samples: [(String, String)] = [
            ("1.250 euro", "it"), ("2026", "it"), ("25%", "it"), ("€1.250", "it"),
            ("10:30", "it"), ("21 euro", "it"), ("42", "de"), ("1,250", "en"),
            ("2026", "en"), ("Alle 10:30 ho pagato 1.250 euro (25%).", "it"),
        ]
        for (input, language) in samples {
            let result = SpokenTextNormalizer.normalize(input, language: language)
            let hasFormatCharacter = result.unicodeScalars.contains { $0.properties.generalCategory == .format }
            #expect(!hasFormatCharacter, "leaked a format character for \"\(input)\" (\(language)): \(Array(result.unicodeScalars))")
        }
    }

    // MARK: - C2: phone numbers and IDs read digit by digit (adversarial)

    @Test("an IT phone number with a country code reads digit by digit, grouped with pauses")
    func italianPhoneNumberDigitByDigit() {
        let expected = "tre nove, tre tre tre, uno due tre quattro cinque sei sette"
        #expect(SpokenTextNormalizer.normalize("+39 333 1234567", language: "it") == expected)
    }

    @Test("an EN phone number with a country code reads digit by digit, grouped with pauses")
    func englishPhoneNumberDigitByDigit() {
        let expected = "one, five five five, one two three four five six seven"
        #expect(SpokenTextNormalizer.normalize("+1 555 1234567", language: "en") == expected)
    }

    @Test("a space-separated digit run with no plus sign still reads digit by digit past the threshold")
    func digitGroupsWithoutPlusStillDigitByDigit() {
        let expected = "three three three, one two three four five six seven"
        #expect(SpokenTextNormalizer.normalize("333 1234567", language: "en") == expected)
    }

    @Test("a glued 7+ digit run with NO separator is a quantity and reads as a cardinal, never digit by digit")
    func gluedLongIntegerReadsAsCardinal() {
        let expected = "one million two hundred thirty-four thousand five hundred sixty-seven"
        #expect(SpokenTextNormalizer.normalize("1234567", language: "en") == expected)
    }

    // MARK: - I1: negative numbers (adversarial)

    @Test("EN a leading minus sign on a bare number reads minus")
    func englishNegativeNumber() {
        #expect(SpokenTextNormalizer.normalize("It is -5 degrees.", language: "en") == "It is minus five degrees.")
    }

    @Test("IT a leading minus sign on a bare number reads meno")
    func italianNegativeNumber() {
        #expect(SpokenTextNormalizer.normalize("-5", language: "it") == "meno cinque")
    }

    // MARK: - I2: version strings (adversarial)

    @Test("EN a version string with two dots spells every segment, losing none")
    func englishVersionString() {
        #expect(SpokenTextNormalizer.normalize("2.0.1", language: "en") == "two point zero point one")
    }

    @Test("IT a version string with two dots spells every segment with punto")
    func italianVersionString() {
        #expect(SpokenTextNormalizer.normalize("2.0.1", language: "it") == "due punto zero punto uno")
    }

    // MARK: - I3: times outside hh:mm (adversarial)

    @Test("EN 24:00 is a valid time and reads as hour hundred")
    func englishTimeTwentyFourHundred() {
        #expect(SpokenTextNormalizer.normalize("24:00", language: "en") == "twenty-four hundred")
    }

    @Test("IT 24:00 is a valid time and reads as just the hour")
    func italianTimeTwentyFourHundred() {
        #expect(SpokenTextNormalizer.normalize("24:00", language: "it") == "ventiquattro")
    }

    @Test("EN an invalid time shape spells both numbers with a space, never a literal colon")
    func englishInvalidTimeDeclinesCleanly() {
        let result = SpokenTextNormalizer.normalize("7:5", language: "en")
        #expect(result == "seven five")
        #expect(!result.contains(":"))
    }

    // MARK: - I4: Italian "un" elision (adversarial)

    @Test("IT one euro by symbol elides to un euro")
    func italianOneEuroSymbolElides() {
        #expect(SpokenTextNormalizer.normalize("€1", language: "it") == "un euro")
    }

    @Test("IT one euro by word elides to un euro")
    func italianOneEuroWordElides() {
        #expect(SpokenTextNormalizer.normalize("1 euro", language: "it") == "un euro")
    }

    @Test("IT twenty-one euro keeps NumberFormatter's own ventuno, not vent'un")
    func italianTwentyOneEuroKeepsCardinalForm() {
        #expect(SpokenTextNormalizer.normalize("21 euro", language: "it") == "ventuno euro")
    }

    @Test("IT one minuto elides to un minuto")
    func italianOneMinuteElides() {
        #expect(SpokenTextNormalizer.normalize("1 minuto", language: "it") == "un minuto")
    }

    // MARK: - I5: Italian day-of-month = 1 (adversarial)

    @Test("IT the first of the month reads as primo, not uno")
    func italianFirstOfMonth() {
        #expect(SpokenTextNormalizer.normalize("1 marzo", language: "it") == "primo marzo")
    }

    @Test("IT the first of the month with a degree sign also reads as primo")
    func italianFirstOfMonthWithDegreeSign() {
        #expect(SpokenTextNormalizer.normalize("1° marzo", language: "it") == "primo marzo")
    }

    @Test("IT the first of the month after an elided article reads il primo, dal primo")
    func italianFirstOfMonthAfterArticle() {
        #expect(SpokenTextNormalizer.normalize("L'1 gennaio, dall'1 aprile", language: "it") == "Il primo gennaio, dal primo aprile")
    }

    @Test("EN a slash date whose first number can't be a month reads day first")
    func englishDayFirstDate() {
        #expect(SpokenTextNormalizer.normalize("13/11/2026", language: "en") == "November thirteenth, twenty twenty-six")
    }

    @Test("a decimal glued to a letter stays as written, never half spelled")
    func decimalGluedToLetter() {
        #expect(SpokenTextNormalizer.normalize("2.5x faster", language: "en") == "2.5x faster")
        #expect(SpokenTextNormalizer.normalize("2,5x più veloce", language: "it") == "2,5x più veloce")
    }

    // MARK: - I6: URL wrapper punctuation (adversarial)

    @Test("a URL wrapped in parentheses is removed with its wrapper, leaving no stray punctuation")
    func urlWrappedInParenthesesRemovedWithWrapper() {
        #expect(SpokenTextNormalizer.normalize("(https://example.com/foo)", language: "en") == "")
    }

    @Test("a removed URL leaves no space before the punctuation after it")
    func urlLeavesNoDanglingPunctuation() {
        #expect(SpokenTextNormalizer.normalize("Visit www.example.com/pricing.", language: "en") == "Visit.")
        #expect(SpokenTextNormalizer.normalize("See https://example.com/a, then (https://example.com/b) come back.", language: "en")
            == "See, then come back.")
    }

    @Test("simple fractions read as fractions; 24/7, a date and 'on 3/4' stay numbers")
    func simpleFractions() {
        #expect(SpokenTextNormalizer.normalize("1/2 of the 3/4 cup and 2/3", language: "en")
            == "one half of the three quarters cup and two thirds")
        #expect(SpokenTextNormalizer.normalize("24/7, on 3/4", language: "en") == "twenty-four seven, on three four")
        #expect(SpokenTextNormalizer.normalize("1/2 litro e 3/4 di farina, il 3/4", language: "it")
            == "un mezzo litro e tre quarti di farina, il tre quattro")
    }

    @Test("a URL's trailing sentence punctuation survives stripping")
    func urlTrailingPunctuationSurvives() {
        let result = SpokenTextNormalizer.normalize("Check this out https://example.com/foo.", language: "en")
        #expect(result.hasSuffix("."))
        #expect(!result.contains("example.com"))
    }

    // MARK: - M1: glued tokens stay unchanged (regression)

    @Test("a glued hyphenated token like COVID-19 is left untouched")
    func gluedHyphenatedTokenUnchanged() {
        #expect(SpokenTextNormalizer.normalize("COVID-19", language: "en") == "COVID-19")
    }

    @Test("an ordinal glued to its number like 3rd reads as the ordinal word")
    func gluedOrdinalReadsAsWord() {
        #expect(SpokenTextNormalizer.normalize("3rd place", language: "en") == "third place")
    }

    // MARK: - M2: number ranges (adversarial)

    @Test("EN a short dash range reads as number to number")
    func englishRange() {
        #expect(SpokenTextNormalizer.normalize("10-12", language: "en") == "ten to twelve")
    }

    @Test("IT a short dash range reads as number a number")
    func italianRange() {
        #expect(SpokenTextNormalizer.normalize("10-12", language: "it") == "dieci a dodici")
    }

    @Test("a range keeps its percent sign or currency on the last number", arguments: [
        ("10-20%", "en", "ten to twenty percent"),
        ("$5-10", "en", "five to ten dollars"),
        ("$5-10 million", "en", "five to ten million dollars"),
        ("5-10 €", "it", "cinque a dieci euro"),
        ("1-2 %", "de", "ein bis zwei Prozent"),
    ])
    func rangeWithUnit(input: String, language: String, expected: String) {
        #expect(SpokenTextNormalizer.normalize(input, language: language) == expected)
    }

    // MARK: - M3: keycap emoji (adversarial)

    @Test("a digit keycap emoji is stripped, not left as a stray symbol")
    func keycapEmojiStripped() {
        let keycap = "\u{31}\u{FE0F}\u{20E3}"
        #expect(SpokenTextNormalizer.normalize("Press \(keycap) to confirm.", language: "en") == "Press to confirm.")
    }

    // MARK: - A: a time range never leaks a literal colon (fix round 2, adversarial)

    @Test("EN a dash-joined time range reads as a time range, dropping hundred on the bare-hour end")
    func englishTimeRange() {
        #expect(SpokenTextNormalizer.normalize("10:30-11:00", language: "en") == "ten thirty to eleven")
    }

    @Test("IT a dash-joined time range reads as a time range")
    func italianTimeRange() {
        #expect(SpokenTextNormalizer.normalize("10:30-11:00", language: "it") == "dieci e trenta a undici")
    }

    @Test("EN a time range inside a sentence never leaves a literal colon behind")
    func englishTimeRangeInSentence() {
        let result = SpokenTextNormalizer.normalize("Meeting from 10:30-11:00 tomorrow.", language: "en")
        #expect(result == "Meeting from ten thirty to eleven tomorrow.")
        #expect(!result.contains(":"))
    }

    // MARK: - B: a plain quantity with no separator is a cardinal, never digit by digit (fix round 2, adversarial)

    @Test("IT a 7-digit quantity with no thousands separator reads as a cardinal, not digit by digit")
    func italianLargeQuantityReadsAsCardinal() {
        let expected = "nel duemilaventisei erano un milione cinquecentomila persone"
        #expect(SpokenTextNormalizer.normalize("nel 2026 erano 1500000 persone", language: "it") == expected)
    }

    @Test("EN a 7-digit quantity with no thousands separator reads as a cardinal, not digit by digit")
    func englishLargeQuantityReadsAsCardinal() {
        let expected = "The year nineteen ninety-nine had one million people."
        #expect(SpokenTextNormalizer.normalize("The year 1999 had 1000000 people.", language: "en") == expected)
    }

    // MARK: - C: a currency symbol glued to a separator-free 7+ digit amount never leaks the symbol (fix round 2, adversarial)

    @Test("EN a dollar sign glued to a 7-digit amount spells the whole amount, not a stranded symbol")
    func englishCurrencySymbolLongAmount() {
        let expected = "one million two hundred thirty-four thousand five hundred sixty-seven dollars"
        #expect(SpokenTextNormalizer.normalize("$1234567", language: "en") == expected)
    }

    @Test("IT a euro sign glued to a 7-digit amount spells the whole amount, not a stranded symbol")
    func italianCurrencySymbolLongAmount() {
        let expected = "un milione duecentotrentaquattromilacinquecentosessantasette euro"
        #expect(SpokenTextNormalizer.normalize("€1234567", language: "it") == expected)
    }

    // MARK: - D: a negative separator-free 7+ digit number still reads minus (fix round 2, adversarial)

    @Test("EN a bare negative 7-digit number reads minus, not a stranded dash")
    func englishNegativeLongNumber() {
        let expected = "minus one million two hundred thirty-four thousand five hundred sixty-seven"
        #expect(SpokenTextNormalizer.normalize("-1234567", language: "en") == expected)
    }

    @Test("EN a negative 7-digit number followed by more words still reads minus")
    func englishNegativeLongNumberInSentence() {
        let expected = "It lost minus one million two hundred thirty-four thousand five hundred sixty-seven dollars."
        #expect(SpokenTextNormalizer.normalize("It lost -1234567 dollars.", language: "en") == expected)
    }

    // MARK: - E: I1 and I4 compose (fix round 2, adversarial)

    @Test("IT a negative one euro amount elides to meno un euro, not meno uno euro")
    func italianNegativeOneEuroElides() {
        #expect(SpokenTextNormalizer.normalize("-1 euro", language: "it") == "meno un euro")
    }

    // MARK: - ISO dates (fix round 2, adversarial)

    @Test("EN an ISO date with a valid month and day reads as a spoken date")
    func englishISODate() {
        #expect(SpokenTextNormalizer.normalize("2026-10-06", language: "en") == "October sixth, twenty twenty-six")
    }

    @Test("IT an ISO date with a valid month and day reads as a spoken date")
    func italianISODate() {
        #expect(SpokenTextNormalizer.normalize("2026-10-06", language: "it") == "sei ottobre duemilaventisei")
    }

    @Test("IT an ISO date on the first of the month reads primo, not uno")
    func italianISODateFirstOfMonth() {
        #expect(SpokenTextNormalizer.normalize("2026-10-01", language: "it") == "primo ottobre duemilaventisei")
    }

    @Test("EN an ISO-shaped date with an invalid month falls through unchanged")
    func englishInvalidISODateUnchanged() {
        #expect(SpokenTextNormalizer.normalize("2026-13-06", language: "en") == "2026-13-06")
    }

    // MARK: - F: negative "uno" only elides before a masculine noun (fix round 3, adversarial)

    @Test("IT a standalone negative one keeps the plain cardinal uno, not un")
    func italianNegativeOneStandaloneStaysUno() {
        #expect(SpokenTextNormalizer.normalize("-1", language: "it") == "meno uno")
    }

    @Test("IT a negative one before an unrelated word keeps uno, not un")
    func italianNegativeOneBeforeAdverbStaysUno() {
        let expected = "La temperatura è meno uno oggi."
        #expect(SpokenTextNormalizer.normalize("La temperatura è -1 oggi.", language: "it") == expected)
    }

    @Test("IT a negative one before a feminine noun keeps uno, same as the positive form today")
    func italianNegativeOneBeforeFeminineNounStaysUno() {
        #expect(SpokenTextNormalizer.normalize("-1 mela", language: "it") == "meno uno mela")
    }

    @Test("IT a negative one before a masculine noun from the I4 list still elides to un")
    func italianNegativeOneBeforeMasculineNounStillElides() {
        #expect(SpokenTextNormalizer.normalize("-1 euro", language: "it") == "meno un euro")
    }

    // MARK: - Mixed range with one bare-hour endpoint (fix round 3, cheap)

    @Test("EN a range with only the first side spelled as hh:mm reads the bare side on the hour")
    func englishMixedTimeRangeBareSecondEndpoint() {
        #expect(SpokenTextNormalizer.normalize("10:30-11", language: "en") == "ten thirty to eleven")
    }

    @Test("IT a range with only the first side spelled as hh:mm reads the bare side on the hour")
    func italianMixedTimeRangeBareSecondEndpoint() {
        #expect(SpokenTextNormalizer.normalize("10:30-11", language: "it") == "dieci e trenta a undici")
    }

    @Test("EN a range with only the second side spelled as hh:mm reads the bare side on the hour")
    func englishMixedTimeRangeBareFirstEndpoint() {
        #expect(SpokenTextNormalizer.normalize("9-10:30", language: "en") == "nine to ten thirty")
    }

    @Test("EN a mixed time range inside a sentence leaves no colon and no stray dash")
    func englishMixedTimeRangeInSentence() {
        let result = SpokenTextNormalizer.normalize("Call between 10:30-11 please.", language: "en")
        #expect(result == "Call between ten thirty to eleven please.")
        #expect(!result.contains(":"))
        #expect(!result.contains("-"))
    }

    // MARK: - Six languages (spelled by macOS 27.2's NumberFormatter)

    @Test("EN reads money, years, decades, times, ordinals and versions", arguments: [
        ("$3.2 million", "three point two million dollars"),
        ("$3.50", "three dollars and fifty cents"),
        ("$2.99", "two dollars and ninety-nine cents"),
        ("in 2026.", "in twenty twenty-six."),
        ("It was 1990.", "It was nineteen ninety."),
        ("1990s", "nineteen nineties"),
        ("the '80s", "the eighties"),
        ("March 21st", "March twenty-first"),
        ("3pm", "three p m"),
        ("3 p.m. tomorrow", "three p m tomorrow"),
        ("10:30am", "ten thirty a m"),
        ("Python 3.10", "Python three point one zero"),
        ("2.0", "two point zero"),
        ("24/7", "twenty-four seven"),
        ("GPT-4.5", "GPT-4.5"),
        ("20°C and -5°C", "twenty degrees Celsius and minus five degrees Celsius"),
        ("12%", "twelve percent"),
    ])
    func englishNumbers(input: String, expected: String) {
        #expect(SpokenTextNormalizer.normalize(input, language: "en") == expected)
    }

    @Test("IT reads cents, thousands, ordinals, dotted times and versions", arguments: [
        ("3,50 €", "tre euro e cinquanta"),
        ("€ 1.200", "milleduecento euro"),
        ("€3,2 milioni", "tre virgola due milioni di euro"),
        ("2° posto", "secondo posto"),
        ("1ª fila", "prima fila"),
        ("alle 10.30", "alle dieci e trenta"),
        ("iOS 17.5", "iOS diciassette punto cinque"),
        ("GPT-4.5", "GPT-4.5"),
        ("12,5%", "dodici virgola cinque per cento"),
        ("21/10/2026", "ventuno ottobre duemilaventisei"),
    ])
    func italianNumbers(input: String, expected: String) {
        #expect(SpokenTextNormalizer.normalize(input, language: "it") == expected)
    }

    @Test("ES reads percent, cents, times, the apocope of one and dates", arguments: [
        ("12%", "doce por ciento"),
        ("3,50 €", "tres euros con cincuenta"),
        ("las 10:30,", "las diez y treinta,"),
        ("1 euro", "un euro"),
        ("21 euros", "veintiún euros"),
        ("1:30", "una y treinta"),
        ("17/10/2026", "diecisiete de octubre de dos mil veintiséis"),
        ("2.ª vez", "segunda vez"),
    ])
    func spanishNumbers(input: String, expected: String) {
        #expect(SpokenTextNormalizer.normalize(input, language: "es") == expected)
    }

    @Test("DE reads percent, thousands, cents, times and dates", arguments: [
        ("12 %", "zwölf Prozent"),
        ("12%", "zwölf Prozent"),
        ("1 %", "ein Prozent"),
        ("2.300", "zweitausenddreihundert"),
        ("3,50 €", "drei Euro fünfzig"),
        ("1 Euro", "ein Euro"),
        ("um 10:30.", "um zehn Uhr dreißig."),
        ("um 10:30 Uhr", "um zehn Uhr dreißig"),
        ("17.10.2026", "siebzehnter Oktober zweitausendsechsundzwanzig"),
        ("am 17.10.2026", "am siebzehnten Oktober zweitausendsechsundzwanzig"),
        ("12 %.", "zwölf Prozent."),
    ])
    func germanNumbers(input: String, expected: String) {
        #expect(SpokenTextNormalizer.normalize(input, language: "de") == expected)
    }

    @Test("FR reads space-grouped numbers, hours, percent and ordinals", arguments: [
        ("2 500 clients", "deux mille cinq cents clients"),
        ("2\u{00A0}500 clients", "deux mille cinq cents clients"),
        ("1\u{202F}200\u{202F}000 euros", "un million deux cent mille euros"),
        ("1 200 000 euros", "un million deux cent mille euros"),
        ("555 123 4567", "cinq cinq cinq, un deux trois, quatre cinq six sept"),
        ("14h30", "quatorze heures trente"),
        ("14h", "quatorze heures"),
        ("1h", "une heure"),
        ("3,5 %", "trois virgule cinq pour cent"),
        ("3,5\u{202F}%", "trois virgule cinq pour cent"),
        ("1er mars", "premier mars"),
        ("3ème", "troisième"),
    ])
    func frenchNumbers(input: String, expected: String) {
        #expect(SpokenTextNormalizer.normalize(input, language: "fr") == expected)
    }

    @Test("PT reads times with the feminine hour, cents and reais", arguments: [
        ("Às 14:30,", "Às catorze e trinta,"),
        ("3,50 €", "três euros e cinquenta"),
        ("2:30", "duas e trinta"),
        ("1:30", "uma e trinta"),
        ("R$ 3,2 milhões", "três vírgula dois milhões de reais"),
        ("1º lugar", "primeiro lugar"),
    ])
    func portugueseNumbers(input: String, expected: String) {
        #expect(SpokenTextNormalizer.normalize(input, language: "pt") == expected)
    }

    @Test("a two-part slash is never a date or a fraction, and an invalid date drops its slashes", arguments: [
        ("12/10", "en", "twelve ten"),
        ("31/13/2026", "it", "trentuno tredici duemilaventisei"),
    ])
    func slashIsNotADate(input: String, language: String, expected: String) {
        #expect(SpokenTextNormalizer.normalize(input, language: language) == expected)
    }

    @Test("sound words in Spanish, German, French and Portuguese are dropped", arguments: [
        ("hola (risas) amigos", "es", "hola amigos"),
        ("wir (lacht) gehen", "de", "wir gehen"),
        ("[musique de fond] bonjour", "fr", "bonjour"),
        ("olá (risos) [música]", "pt", "olá"),
    ])
    func soundWordsInOtherLanguages(input: String, language: String, expected: String) {
        #expect(SpokenTextNormalizer.normalize(input, language: language) == expected)
    }
}
