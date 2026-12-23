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
        Example(language: "es", text: "Vivo en la Calle Mayor 15, 28013 Madrid, desde 2019.", hidden: ["Mayor 15", "28013"], left: ["desde 2019"]),
        Example(language: "fr", text: "J'habite 12 rue de la Paix, 75002 Paris, depuis mars.", hidden: ["rue de la Paix", "75002"], left: ["depuis mars"]),
        Example(language: "it", text: "Abita a Brescia in via Trento.", hidden: ["Trento"]),
        Example(language: "de", text: "Er wohnt in der Lindenstraße 7, 10969 Berlin, seit Juli 2024.", hidden: ["Lindenstraße 7", "10969"], left: ["seit Juli 2024"]),
    ]

    @Test("e-mail and street addresses are hidden", arguments: written)
    func hidesAddresses(_ example: Example) async { await check(example) }

    static let names: [Example] = [
        Example(language: "it", text: "Buongiorno, sono Giulia Ferri. Marco Bianchi arriva dopo, poi Giulia lo chiama.", hidden: ["Giulia", "Ferri", "Marco", "Bianchi"], left: ["arriva dopo"]),
        Example(language: "en", text: "This is Laura Bennett. Dr. Okonkwo will join, and Laura sends the notes in May.", hidden: ["Laura", "Bennett", "Okonkwo"], left: ["will join", "in May"]),
        Example(language: "es", text: "Soy Lucía Moreno. El señor Etxeberria llega tarde y Lucía empieza.", hidden: ["Lucía", "Moreno", "Etxeberria"], left: ["llega tarde"]),
        Example(language: "es", text: "Itxaro Goikoetxea no pudo venir. Gracias.", hidden: ["Itxaro", "Goikoetxea"], left: ["no pudo venir. Gracias."]),
        Example(language: "fr", text: "Je m'appelle Camille Lefèvre. Julien Moreau arrive, dit Camille.", hidden: ["Camille", "Lefèvre", "Julien", "Moreau"], left: ["arrive"]),
        Example(language: "de", text: "Hier ist Sabine Krüger. Herr Weber kommt später, sagt Sabine.", hidden: ["Sabine", "Krüger", "Weber"], left: ["kommt später"]),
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
        let finder = PersonalDataFinder(
            rules: PersonalDataRules(placeholders: Self.placeholders), limit: .milliseconds(50),
            makeTagger: { _ in WordTagger(isPerson: { _ in false }, nouns: { _ in [] }, people: { _ in Thread.sleep(forTimeInterval: 2); return [] }) }
        )
        let search = await finder.search(content)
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
