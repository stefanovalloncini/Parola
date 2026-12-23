import Foundation
import os
import Testing
@testable import ParolaCore

/// Every person, number and address here is made up. The numbers are the ones their issuers publish for tests and films.
@Suite("Personal data finder")
struct PersonalDataFinderTests {
    struct Example: Sendable, CustomTestStringConvertible {
        let language: String
        /// `|` starts another segment.
        let text: String
        var hidden: [String] = []
        var left: [String] = []

        var testDescription: String { "\(language): \(text)" }
    }

    static let placeholders = PersonalDataPlaceholders(labels: [
        .name: "NAME", .phone: "PHONE", .email: "E-MAIL", .address: "ADDRESS", .card: "CARD", .iban: "IBAN", .idNumber: "ID NUMBER",
        .word: "HIDDEN",
    ])

    /// Without the system's names, so a test reads the same on a Mac that has them and one that hasn't.
    static func finder(
        kinds: Set<PersonalDataKind> = Set(PersonalDataKind.choices), words: [String] = [], people: [String] = [], tagger: WordTagger? = nil
    ) -> PersonalDataFinder {
        PersonalDataFinder(
            rules: PersonalDataRules(kinds: kinds, words: words, placeholders: placeholders), people: people, makeTagger: { _ in tagger }
        )
    }

    private func hiding(_ example: Example) async -> String {
        let segments = example.text.split(separator: "|").enumerated().map {
            TranscriptSegment(id: $0.offset, start: Double($0.offset), end: Double($0.offset) + 1, text: String($0.element))
        }
        let transcript = Transcript(segments: segments, language: example.language, modelName: "")
        let search = await Self.finder().search(PersonalDataContent(transcript: transcript))
        return search.mask().hiding(transcript).segments.map(\.text).joined(separator: "|")
    }

    private func check(_ example: Example) async {
        let out = await hiding(example)
        for words in example.hidden { #expect(!out.localizedCaseInsensitiveContains(words), "\(words) is still in: \(out)") }
        for words in example.left { #expect(out.contains(words), "\(words) went from: \(out)") }
    }

    static let phones: [Example] = [
        Example(language: "it", text: "Il mio numero è 347 555 0123, chiamami dopo le 18.30.", hidden: ["347", "0123"], left: ["dopo le 18.30"]),
        Example(language: "it", text: "Chiama lo 06 5550 1234 oppure il +39 347 555 0145.", hidden: ["5550 1234", "0145"]),
        Example(language: "it", text: "Il numero è 3 4 7, 5 5, 5 0, 1 2 3. Grazie.", hidden: ["5 5", "1 2 3"], left: ["Grazie"]),
        Example(language: "it", text: "Segnati 347 55|50 123, è il suo cellulare.", hidden: ["347 55", "50 123"], left: ["è il suo cellulare"]),
        Example(language: "it", text: "Il cellulare è tre quattro sette cinque cinque cinque zero uno due tre.", hidden: ["quattro", "zero uno"]),
        Example(language: "en", text: "You can reach me at (212) 555-0147 until five.", hidden: ["212", "0147"], left: ["until five"]),
        Example(language: "en", text: "Call 555-0163 or, uh, 1-800-555-0199.", hidden: ["0163", "0199"]),
        Example(language: "en", text: "The London office is 020 7946 0958, extension 12.", hidden: ["7946", "0958"], left: ["extension 12"]),
        Example(language: "es", text: "Mi móvil es el 612 34 56 78, y el fijo 91 123 45 67.", hidden: ["612", "56 78", "45 67"], left: ["y el fijo"]),
        Example(language: "es", text: "Llámame al 6 1 2 3 4 5 6 7 8.", hidden: ["3 4 5 6"]),
        Example(language: "fr", text: "Vous pouvez me joindre au 06 39 98 00 12 ou au +33 1 99 00 12 34.", hidden: ["39 98", "99 00"], left: ["ou au"]),
        Example(language: "fr", text: "C'est le 06.39.98.00.47, merci.", hidden: ["39.98"], left: ["merci"]),
        Example(language: "de", text: "Meine Nummer ist 0171 3920012, im Büro 030 23125 012.", hidden: ["3920012", "23125"], left: ["im Büro"]),
        Example(language: "de", text: "Rufen Sie +49 (0) 30 23125 099 an.", hidden: ["23125", "099"], left: ["Rufen Sie", "an."]),
    ]

    @Test("phone numbers are hidden however they are said or written", arguments: phones)
    func hidesPhones(_ example: Example) async { await check(example) }

    static let ordinaryNumbers: [Example] = [
        Example(language: "en", text: "We grew in 2019, 2020, 2021 and 2022, from 1,250,000 to 3,500,000 dollars.", left: ["2019, 2020, 2021 and 2022", "1,250,000", "3,500,000"]),
        Example(language: "en", text: "Order number 4155550123 ships on 12/23/2026 at 10:45.", left: ["4155550123", "12/23/2026", "10:45"]),
        Example(language: "en", text: "Pages 12, 14, 18, 22, 25, then one, two, three, four, five, six, seven, eight.", left: ["12, 14, 18, 22, 25", "one, two, three, four, five, six, seven, eight"]),
        Example(language: "en", text: "It was 20.5, 21.3, 22.8, and pi is 3.14159265.", left: ["20.5, 21.3, 22.8", "3.14159265"]),
        Example(language: "it", text: "Il preventivo è di 3.500.000.000 lire, cioè 1.807.599 euro, ordine 3401234567.", left: ["3.500.000.000", "1.807.599", "3401234567"]),
        Example(language: "it", text: "Riunioni alle 09.30, 10.45, 11.30 e 14.00 del 23.12.2026.", left: ["09.30, 10.45, 11.30 e 14.00", "23.12.2026"]),
        Example(language: "it", text: "Nel 2024 ne abbiamo venduti 600, 750, 800 al mese.", left: ["2024", "600, 750, 800"]),
        Example(language: "es", text: "Son 612.345.678 euros y el pedido 698765432.", left: ["612.345.678", "698765432"]),
        Example(language: "fr", text: "Le budget est de 600 000 000 euros, soit 12,5 % de 1998 à 2026.", left: ["600 000 000", "12,5 %", "1998 à 2026"]),
        Example(language: "de", text: "Das kostet 850.000.000 Euro, Rechnung 0301234567 vom 01.02.2026.", left: ["850.000.000", "0301234567", "01.02.2026"]),
        Example(language: "de", text: "Telefonkonferenz am 23.12. um 14 Uhr, Budget 1 250 000.", left: ["23.12. um 14 Uhr", "1 250 000"]),
        Example(language: "de", text: "Wir sind im Juli 2024 auf Platz 3 gelandet.", left: ["im Juli 2024", "Platz 3"]),
    ]

    @Test("years, prices, times, lists and order numbers stay as they are", arguments: ordinaryNumbers)
    func leavesOrdinaryNumbers(_ example: Example) async { await check(example) }

    static let provedNumbers: [Example] = [
        Example(language: "en", text: "The card is 4242 4242 4242 4242, expires 04/28.", hidden: ["4242"], left: ["expires 04/28"]),
        Example(language: "en", text: "It's 3782 822463 10005, an Amex.", hidden: ["822463"], left: ["an Amex"]),
        Example(language: "it", text: "La carta è 5555 5555|5555 4444.", hidden: ["5555", "4444"]),
        Example(language: "es", text: "La tarjeta 4 0 0 0 0 5 6 6 5 5 6 6 5 5 5 6.", hidden: ["5 6 6 5"]),
        Example(language: "de", text: "Karte 6011-1111-1111-1117, bitte.", hidden: ["1117"], left: ["bitte"]),
        Example(language: "it", text: "L'IBAN è IT60 X054 2811 1010 0000 0123 456.", hidden: ["X054", "0123"]),
        Example(language: "it", text: "iban it 60 x 05428 11101 0000 0012 3456 grazie", hidden: ["05428", "3456"], left: ["grazie"]),
        Example(language: "es", text: "La cuenta es ES91 2100 0418 4502 0005 1332.", hidden: ["2100", "1332"]),
        Example(language: "fr", text: "Mon IBAN : FR14 2004 1010 0505 0001 3M02 606.", hidden: ["2004", "3M02", "606"]),
        Example(language: "de", text: "Die IBAN lautet DE89 3704 0044|0532 0130 00.", hidden: ["3704", "0532", "0130"]),
        Example(language: "en", text: "Pay GB82 WEST 1234 5698 7654 32 by Friday.", hidden: ["WEST", "7654"], left: ["by Friday"]),
        Example(language: "it", text: "Il codice fiscale è RSSMRA85T10A562S.", hidden: ["RSSMRA85T10A562S"]),
        Example(language: "it", text: "Codice fiscale RSS MRA 85 T 10 A 562 S, corretto?", hidden: ["RSS MRA", "562"], left: ["corretto?"]),
        Example(language: "es", text: "Mi DNI es 12345678Z y su NIE es X1234567L.", hidden: ["12345678", "1234567L"], left: ["y su NIE"]),
        Example(language: "fr", text: "Mon numéro de sécurité sociale est le 2 55 08 14 168 025 38.", hidden: ["168 025"]),
        Example(language: "de", text: "Meine Steuer-ID ist 86 095 742 719.", hidden: ["095 742"]),
        Example(language: "en", text: "My social is 078-05-1120, okay.", hidden: ["078-05", "1120"], left: ["okay"]),
    ]

    @Test("cards, IBANs and identity numbers are hidden", arguments: provedNumbers)
    func hidesProvedNumbers(_ example: Example) async { await check(example) }

    static let written: [Example] = [
        Example(language: "it", text: "Scrivi a giulia.ferri@example.com oppure a marco punto bianchi chiocciola example punto it.", hidden: ["giulia", "bianchi", "example"], left: ["oppure a"]),
        Example(language: "en", text: "Mail tom at gmail dot com, or tom.hargreaves at example.org.", hidden: ["tom", "gmail", "hargreaves"]),
        Example(language: "en", text: "Look at example.com for the plan.", left: ["Look at example.com for the plan."]),
        Example(language: "es", text: "Mi correo es lucia guion bajo moreno arroba example punto es.", hidden: ["moreno", "arroba"], left: ["Mi correo es"]),
        Example(language: "fr", text: "Écrivez à camille.lefevre arobase example.fr.", hidden: ["camille", "lefevre"]),
        Example(language: "de", text: "Schreiben Sie an sabine.krueger@example.de.", hidden: ["krueger"], left: ["Schreiben Sie an"]),
        Example(language: "it", text: "Abito in via Giuseppe Garibaldi 12, 25121 Brescia, al terzo piano.", hidden: ["Garibaldi", "25121", "Brescia"], left: ["al terzo piano"]),
        Example(language: "en", text: "She lives at 48 Maple Street, Springfield, IL 62704, near the park.", hidden: ["48 Maple", "62704"], left: ["near the park"]),
        Example(language: "en", text: "We store it at 14 Harbor Street, Whitby.\nI check the lens every morning.", hidden: ["14 Harbor"], left: ["I check the lens"]),
        Example(language: "en", text: "Send it to 14 Harbor Street, Whitby. In the morning somebody is there.", hidden: ["14 Harbor"], left: ["In the morning"]),
        Example(language: "en", text: "The parcel goes to 9 Mill Lane, St. Albans, AL1 3JQ, by Friday.", hidden: ["9 Mill", "Albans", "AL1"], left: ["by Friday"]),
        Example(language: "es", text: "Vivo en la Calle Mayor 15, 28013 Madrid, desde 2019.", hidden: ["Mayor 15", "28013"], left: ["desde 2019"]),
        Example(language: "fr", text: "J'habite 12 rue de la Paix, 75002 Paris, depuis mars.", hidden: ["rue de la Paix", "75002"], left: ["depuis mars"]),
        Example(language: "it", text: "Abita a Brescia in via Trento.", hidden: ["Trento"]),
        Example(language: "de", text: "Er wohnt in der Lindenstraße 7, 10969 Berlin, seit Juli 2024.", hidden: ["Lindenstraße 7", "10969"], left: ["seit Juli 2024"]),
    ]

    @Test("e-mail and street addresses are hidden", arguments: written)
    func hidesAddresses(_ example: Example) async { await check(example) }

    /// A task or a sentence opens with a word that has its capital from there alone.
    static let openedByAWord: [Example] = [
        Example(language: "en", text: "Call Marta Ferri on 212 555 0147.|Send Okonkwo the slides.|Ask Marta about it.", hidden: ["Marta", "Ferri", "0147"], left: ["Call [NAME", "Send ", "Ask [NAME", "about it"]),
        Example(language: "it", text: "Chiama Marta Ferri lunedì.|Manda Marta dal notaio.|Avvisa Ferri.", hidden: ["Marta", "Ferri"], left: ["Chiama [NAME", "Manda [NAME", "Avvisa [NAME"]),
        Example(language: "es", text: "Llama a Marta Etxeberria.|Avisa Marta Etxeberria mañana.|Hola Marta.", hidden: ["Marta", "Etxeberria"], left: ["Llama a [NAME", "Avisa [NAME", "Hola [NAME"]),
        Example(language: "fr", text: "Appelle Camille Lefèvre demain.|Relance Vasseur.|Merci Camille.", hidden: ["Camille", "Lefèvre", "Vasseur"], left: ["Appelle [NAME", "Relance [NAME", "Merci [NAME"]),
        Example(language: "de", text: "Ruf Sabine Krüger an.|Schick Sabine die Folien.|Frag Krüger.", hidden: ["Sabine", "Krüger"], left: ["Ruf [NAME", "Schick [NAME", "Frag [NAME", "die Folien"]),
    ]

    @Test("the verb a task opens with is no part of the name after it", arguments: openedByAWord)
    func leavesTheVerb(_ example: Example) async { await check(example) }

    static let readOutInParts: [Example] = [
        Example(language: "it", text: "Il mio numero è 347 55|Ok.|50 123, grazie.", hidden: ["347", "50 123"], left: ["Il mio numero è [PHONE]|Ok.|", "grazie"]),
        Example(language: "it", text: "Il mio numero è 347 55|Sì, scrivo.|e poi 50 123.", hidden: ["347", "50 123"], left: ["|Sì, scrivo.|e poi [PHONE]"]),
        Example(language: "en", text: "It's 020 7946|Yes.|0958, extension 12.", hidden: ["7946", "0958"], left: ["|Yes.|", "extension 12"]),
        Example(language: "it", text: "Segna: 333 555|Aspetta un attimo.|Dimmi.|01 99.", hidden: ["333", "01 99"], left: ["|Aspetta un attimo.|Dimmi.|"]),
        Example(language: "en", text: "The card is 4242 4242|Mm-hm.|4242 4242.", hidden: ["4242"], left: ["|Mm-hm.|"]),
        Example(language: "it", text: "L'IBAN è IT60 X054 2811|Ok.|1010 0000 0123 456.", hidden: ["X054", "1010", "456"], left: ["|Ok.|"]),
        Example(language: "it", text: "Il codice fiscale è RSSMRA85T10|Ok.|A562S, corretto?", hidden: ["RSSMRA", "A562S"], left: ["|Ok.|", "corretto?"]),
        Example(language: "de", text: "Meine Nummer ist null eins sieben eins|Ja.|drei neun zwei null null eins zwei.", hidden: ["sieben", "neun"], left: ["|Ja.|"]),
        Example(language: "en", text: "Reach me on oh double seven double oh nine four six oh nine five eight.", hidden: ["double", "nine five"], left: ["Reach me on"]),
        Example(language: "en", text: "We sold 600 in May|Okay.|and 750 in June, 2024|Great.|was better.", left: ["600 in May|Okay.|and 750 in June, 2024|Great.|was better"]),
    ]

    @Test("a number read out while the other person says ok is hidden whole, and the ok stays", arguments: readOutInParts)
    func hidesAroundAnAside(_ example: Example) async { await check(example) }

    @Test("a speaker's first name is hidden however short it is, and the word it is spelled like stays", arguments: [
        ("Ben", "en", "Thanks, Ben. Then Ben left.", ["Ben"], [String]()),
        ("Bo Andersson", "en", "Morning, Bo. Bo Andersson is here.", ["Bo", "Andersson"], ["Morning, "]),
        ("Ed Miller", "en", "Fine Ed, we edited it.", ["Ed,", "Miller"], ["Fine ", "we edited it"]),
        ("Al Moreno", "en", "Is Al coming? Al said so.", ["Al "], ["coming?"]),
        ("Van Tran", "en", "Ask Van about the van.", ["Van"], ["Ask ", "about the van"]),
        ("Sun-hee Bae", "en", "Sun-hee is out. The sun is out.", ["Sun-hee"], ["The sun is out."]),
        ("Jan Weber", "de", "Jans Auto steht dort.", ["Jans"], ["Auto steht dort."]),
        ("أحمد منصور", "ar", "شكرا أحمد على الحضور.", ["أحمد"], ["شكرا"]),
        ("Lo", "en", "Lo will call.", ["Lo "], ["will call"]),
        ("Ben Carter", "it", "Un lavoro ben fatto. Ben Carter arriva.", ["Ben", "Carter"], ["ben fatto", "arriva"]),
        ("Lo Presti", "it", "Lo so. Presti lo sa, e lo dice Lo Presti.", ["Presti"], ["Lo so.", " lo sa"]),
        ("Al Moreno", "it", "Al mare non vado. Moreno va al lago.", ["Moreno"], ["va al lago"]),
    ])
    func shortNames(speaker: String, language: String, text: String, hidden: [String], left: [String]) async {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: text, speaker: speaker)], language: language, modelName: ""
        )
        let copy = await Self.finder().search(PersonalDataContent(transcript: transcript)).mask().hiding(transcript).segments[0]
        #expect(copy.speaker == "[NAME 1]")
        for words in hidden { #expect(!copy.text.contains(words), "\(copy.text)") }
        for words in left { #expect(copy.text.contains(words), "\(copy.text)") }
    }

    @Test("two sentences about one person stay two, with a full stop at the line's end or without one")
    func sentencesStayApart() async {
        let transcript = Transcript(
            segments: ["Ciao Giulia.", "Giulia arriva domani", "con Giulia", "Giulia lo sa. John F. Kennedy no."].enumerated().map {
                TranscriptSegment(id: $0.offset, start: Double($0.offset), end: Double($0.offset) + 1, text: $0.element, speaker: "Giulia Ferri")
            },
            language: "it", modelName: ""
        )
        let hidden = await Self.finder().search(PersonalDataContent(transcript: transcript)).mask().hiding(transcript)
        #expect(hidden.segments.map(\.text) == ["Ciao [NAME 1].", "[NAME 1] arriva domani", "con [NAME 1]", "[NAME 1] lo sa. [NAME 2] no."])
    }

    @Test("a known name in lower case or written as one word is hidden where a person types it", arguments: [
        "cosa ha detto ferretti?", "Cosa ha detto ferretti a Marco?", "richiamare ferretti", "https://linkedin.com/in/giuliaferretti", "@giuliaferretti_",
        "#GiuliaFerretti", "gferretti92",
    ])
    func typedNames(_ note: String) async {
        let content = PersonalDataContent(
            transcript: Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Buongiorno.", speaker: "Giulia Ferretti")], language: "it", modelName: ""
            ),
            title: "giuliaferretti", takeNotes: [TakeNote(time: 1, text: note)]
        )
        let hidden = await Self.finder().search(content).mask().hiding(content)
        #expect(!hidden.takeNotes[0].text.lowercased().contains("ferretti"), "\(hidden.takeNotes[0].text)")
        #expect(hidden.title == "[NAME 1]")
    }

    @Test("a part copied alone is hidden with what the whole transcript says")
    func aPartAlone() async {
        var transcript = Transcript(
            segments: ["Mi chiamo Dario Pautasso, il numero è 45 50 19 28.", "Il cellulare è 347 55", "50 123, chiamami."].enumerated().map {
                TranscriptSegment(id: $0.offset, start: Double($0.offset), end: Double($0.offset) + 1, text: $0.element)
            },
            language: "it", modelName: ""
        )
        transcript.summary = Summary(text: "Pautasso risponde al 45501928.")
        let finder = Self.finder()
        let whole = await finder.search(PersonalDataContent(transcript: transcript)).mask()
        for (part, left) in [("Pautasso risponde al 45501928.", "[NAME 1] risponde al [PHONE]."), ("50 123, chiamami.", "[PHONE], chiamami.")] {
            let hidden = await finder.search(PersonalDataContent(texts: [part]), after: whole).mask().hiding(part)
            #expect(hidden == left)
        }
    }

    @Test("a word that is also someone's surname stays a word, in the transcript and in a line of it copied alone")
    func surnamesThatAreWords() async {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "Allora Conti, i conti di Milano non tornano, e il price è alto per Roma.", speaker: "Anna Conti"),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "Ne parlo con Paul.", speaker: "Paul Rice"),
            ],
            language: "it", modelName: ""
        )
        let whole = await Self.finder().search(PersonalDataContent(transcript: transcript)).mask()
        #expect(whole.hiding(transcript).segments[0].text == "Allora [NAME 1], i conti di Milano non tornano, e il price è alto per Roma.")
        let line = await Self.finder().search(PersonalDataContent(texts: ["i conti non tornano"]), after: whole).mask()
        #expect(line.hiding("i conti non tornano") == "i conti non tornano")
    }

    static let names: [Example] = [
        Example(language: "it", text: "Buongiorno, sono Giulia Ferri. Marco Bianchi arriva dopo, poi Giulia lo chiama.", hidden: ["Giulia", "Ferri", "Marco", "Bianchi"], left: ["arriva dopo"]),
        Example(language: "en", text: "This is Laura Bennett. Dr. Okonkwo will join, and Laura sends the notes in May.", hidden: ["Laura", "Bennett", "Okonkwo"], left: ["will join", "in May"]),
        Example(language: "es", text: "Soy Lucía Moreno. El señor Etxeberria llega tarde y Lucía empieza.", hidden: ["Lucía", "Moreno", "Etxeberria"], left: ["llega tarde"]),
        Example(language: "es", text: "Itxaro Goikoetxea no pudo venir. Gracias.", hidden: ["Itxaro", "Goikoetxea"], left: ["no pudo venir. Gracias."]),
        Example(language: "fr", text: "Je m'appelle Camille Lefèvre. Julien Moreau arrive, dit Camille.", hidden: ["Camille", "Lefèvre", "Julien", "Moreau"], left: ["arrive"]),
        Example(language: "de", text: "Hier ist Sabine Krüger. Herr Weber kommt später, sagt Sabine.", hidden: ["Sabine", "Krüger", "Weber"], left: ["kommt später"]),
        Example(language: "de", text: "Frag Sabine Montag, ob sie am Montag kann.", hidden: ["Sabine"], left: ["am Montag kann"]),
        Example(language: "de", text: "Evas Auto. Eva kommt.", hidden: ["Eva"], left: ["Auto", "kommt"]),
        Example(language: "en", text: "my name is tobias renner and you can call me", hidden: ["tobias", "renner"], left: ["and you can call me"]),
        Example(language: "es", text: "John F. Kennedy vino en mayo.", hidden: ["John", "Kennedy"], left: ["vino en mayo"]),
    ]

    @Test("names are hidden without the system's help when they are common, introduced or titled", arguments: names)
    func hidesNames(_ example: Example) async { await check(example) }

    @Test("a speaker, their first name and their surname are one [NAME 1], and another speaker is [NAME 2]")
    func onePersonOneNumber() async {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "Ciao Oyelaran, hai visto Kerbrat?", speaker: "Solenn Kerbrat"),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "Solenn, eccomi. SOLENN KERBRAT, giusto? solenn?", speaker: "Tunde Oyelaran"),
            ],
            language: "it", modelName: ""
        )
        let search = await Self.finder().search(PersonalDataContent(transcript: transcript, title: "chiamata con solenn"))
        let hidden = search.mask().hiding(transcript)

        #expect(hidden.segments.map(\.speaker) == ["[NAME 1]", "[NAME 2]"])
        #expect(hidden.segments.map(\.text) == ["Ciao [NAME 2], hai visto [NAME 1]?", "[NAME 1], eccomi. [NAME 1], giusto? [NAME 1]?"])
        #expect(search.mask().hiding(name: "chiamata con solenn") == "chiamata con [NAME 1]")
        #expect(search.count().byKind == [.name: 2])
    }

    @Test("a name only the title or the file's name holds is hidden there")
    func namesInTitlesAlone() async {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.")], language: "en", modelName: "",
            sourceURL: URL(fileURLWithPath: "/tmp/interview_laura.m4a")
        )
        let content = PersonalDataContent(transcript: transcript, title: "Call with Laura Bennett")
        let hidden = await Self.finder().search(content).mask().hiding(content)
        #expect(hidden.title == "Call with [NAME 1]")
        #expect(hidden.transcript.sourceURL?.lastPathComponent == "interview_[NAME 1].m4a")
    }

    @Test("Parola's own labels for a voice nobody named are no names")
    func unnamedSpeakersStay() async {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "Speaker 2")], language: "en", modelName: ""
        )
        let search = await Self.finder().search(PersonalDataContent(transcript: transcript))
        #expect(search.findings.isEmpty)
        #expect(search.mask().hiding(transcript).segments[0].speaker == "Speaker 2")
    }

    @Test("a name the system hears once is hidden everywhere, and a word that is also a name stays where it is a word")
    func systemNamesReachEveryField() async {
        let text = "Ne parliamo con Zorana. La rosa è bella. Rosa è un colore."
        let tagger = WordTagger(isPerson: { _ in false }, nouns: { _ in [] }, people: { said in
            [(said as NSString).range(of: "Zorana")].compactMap(Range.init)
        })
        let content = PersonalDataContent(
            transcript: Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: text)], language: "it", modelName: ""),
            takeNotes: [TakeNote(time: 1, text: "Chiedere a Zorana")]
        )
        let hidden = await Self.finder(people: ["Rosa Marchetti"], tagger: tagger).search(content).mask().hiding(content)

        #expect(hidden.transcript.segments[0].text == "Ne parliamo con [NAME 1]. La rosa è bella. Rosa è un colore.")
        #expect(hidden.takeNotes[0].text == "Chiedere a [NAME 1]")
    }

    @Test("without the system's names the search says so, and still ends")
    func saysWhenNamesCantBeLookedUp() async {
        let content = PersonalDataContent(texts: ["The invoice is ready and the meeting starts at nine tomorrow."])
        let held = DispatchSemaphore(value: 0)
        let finder = PersonalDataFinder(
            rules: PersonalDataRules(placeholders: Self.placeholders), limit: .milliseconds(50),
            makeTagger: { _ in WordTagger(isPerson: { _ in false }, nouns: { _ in [] }, people: { _ in _ = held.wait(timeout: .now() + 60); return [] }) }
        )
        let search = await finder.search(content)
        held.signal()
        #expect(!search.looksUpNames)
    }

    @Test("a number the transcript introduces as a phone is hidden in the summary, where nothing says it is one")
    func aNumberIsKnownAgain() async {
        var transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "My phone number is 4 5 5, 0 1 9 2, 8.")], language: "en", modelName: ""
        )
        transcript.summary = Summary(text: "Asked to use 45501928 from now on.")
        let hidden = await Self.finder().search(PersonalDataContent(transcript: transcript)).mask().hiding(transcript)
        #expect(hidden.summary?.text == "Asked to use [PHONE] from now on.")
    }

    @Test("the person's own words are hidden in any case, across a line break and in a file's name")
    func ownWords() async {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "This is project"),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "falcon, not the falconer."),
            ],
            language: "en", modelName: "", sourceURL: URL(fileURLWithPath: "/Users/someone/project_falcon.m4a")
        )
        let hidden = await Self.finder(kinds: [], words: ["Project Falcon"]).search(PersonalDataContent(transcript: transcript))
            .mask().hiding(transcript)
        #expect(hidden.segments.map(\.text) == ["This is [HIDDEN]", "not the falconer."])
        #expect(hidden.sourceURL?.path == "/[HIDDEN].m4a")
    }

    @Test("a word of the person's own is hidden in the forms it takes, as one finding", arguments: [
        "StudioAurora", "studioaurora.it", "Studio.Aurora", "Falcons", "studioaurora_falcon2", "ProjectFalcon", "Falcon's",
    ])
    func formsOfOwnWords(_ written: String) async {
        let search = await Self.finder(kinds: [], words: ["Studio Aurora", "Falcon"]).search(PersonalDataContent(texts: [written, "falconry"]))
        let hidden = search.mask().hiding(written).lowercased()
        #expect(!hidden.contains("aurora") && !hidden.contains("falcon"), "\(hidden)")
        #expect(search.mask().hiding("falconry") == "falconry")
        #expect(Set(search.findings.map(\.id)).isSubset(of: ["word:studioaurora", "word:falcon"]))
    }

    @Test("a name edited out of a line isn't left in the words it was heard with, and a link with a joined name goes")
    func editedLines() async {
        let transcript = Transcript(
            segments: [TranscriptSegment(
                id: 0, start: 0, end: 1, text: "Ask someone else.", speaker: "Laura Bennett",
                words: ["Ask", "Quillfeather", "else."].map { WordTiming(id: $0, word: $0, start: 0, end: 1, probability: 1) }
            )],
            language: "en", modelName: "", sourceURL: URL(string: "https://video.example/@laurabennett/12")
        )
        let hidden = await Self.finder().search(PersonalDataContent(transcript: transcript)).mask().hiding(transcript)
        #expect(hidden.segments[0].words == nil)
        #expect(hidden.sourceURL == nil)
    }

    @Test("a finding left as it is stays, and everything else is still hidden")
    func leavingAFinding() async throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Giulia Ferri: giulia@example.com, 347 555 0123.", speaker: "Giulia Ferri")],
            language: "it", modelName: ""
        )
        let search = await Self.finder().search(PersonalDataContent(transcript: transcript))
        let name = try #require(search.findings.first { $0.kind == .name })
        let hidden = search.mask(leaving: [name.id]).hiding(transcript)
        #expect(hidden.segments[0].speaker == "Giulia Ferri")
        #expect(hidden.segments[0].text == "Giulia Ferri: [E-MAIL], [PHONE].")
        #expect(search.count(leaving: [name.id]).byKind == [.email: 1, .phone: 1])
    }
}
