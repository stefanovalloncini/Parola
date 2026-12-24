import Testing
@testable import ParolaCore

@Suite("Chapters at the lines they speak of")
struct ChapterLinesTests {
    private let party = [
        "La festa di quartiere è sabato dodici giugno.", "Abbiamo la piazza dalle dieci del mattino.",
        "Nora chiede al Comune in prestito almeno venti tavoli.", "Leo chiede alla band questa settimana.",
        "Ognuno porta qualcosa da mangiare.", "Se piove ci spostiamo sotto il portico.", "La prossima riunione è martedì sera.",
    ]

    /// Lines of four seconds, each starting half a second into its own.
    private func lines(_ texts: [String]) -> [TranscriptSegment] {
        texts.enumerated().map { TranscriptSegment(id: $0.offset, start: Double($0.offset) * 4 + 0.5, end: Double($0.offset) * 4 + 4, text: $0.element) }
    }

    private func settled(_ chapters: [(String, Double)], on texts: [String]) -> [Double] {
        ChapterLines.settled(chapters.map { Chapter(title: $0.0, start: $0.1) }, on: lines(texts)).map(\.start)
    }

    @Test("a chapter a line late or early moves to the one line that has its words")
    func movesToItsLine() {
        #expect(settled([("Festa di quartiere", 0), ("Tavoli richiesti", 12), ("Prossima riunione", 24)], on: party) == [0, 8, 24])
        #expect(settled([("Tavolo in prestito", 4)], on: party) == [8])
        #expect(settled([("会議室の予約", 8)], on: ["おはようございます。", "会議室を予約します。", "次は予算です。"]) == [4])
    }

    @Test("a chapter stays when its line has its words, when none has, and when two have them alike")
    func staysInDoubt() {
        #expect(settled([("Band richiesta", 12), ("Cibo condiviso", 16)], on: party) == [12, 16])
        #expect(settled([("Musica e tavoli", 12)], on: party) == [12])
        let heating = ["Buongiorno.", "Il riscaldamento è rotto.", "Che freddo.", "Il riscaldamento va cambiato.", "Bene."]
        #expect(settled([("Riscaldamento", 8)], on: heating) == [8])
        #expect(settled([("Riscaldamento", 0)], on: heating) == [0])
    }

    @Test("a chapter never passes its neighbor or lands on it")
    func keepsTheOrder() {
        #expect(settled([("Piazza e band", 8), ("Tavoli", 12)], on: ["Ciao.", "Dunque.", "Ecco la piazza.", "Eccoci.", "Bene."]) == [8, 12])
        #expect(settled([("Orari", 8), ("Tavoli in prestito", 12)], on: party) == [8, 12])
    }

    @Test("a time that is no line's own is looked for in the whole part, but not by a word many lines have")
    func findsMadeUpTimes() {
        let filler = Array(repeating: "Bene, avanti così con il lavoro.", count: 12)
        let meeting = ["Cominciamo."] + filler + ["Passiamo alla gita di primavera."] + filler
        #expect(settled([("Gita di primavera", 22)], on: meeting) == [52])
        #expect(settled([("Lavoro", 22)], on: ["Cominciamo.", "Allora.", "Ecco.", "Dunque.", "Sì.", "No."] + filler) == [22])
    }

    @Test("both summaries and generated chapters are settled")
    func servicesSettle() async throws {
        let transcript = Transcript(segments: lines(party + ["Allora ci vediamo tutti in piazza, e chi può arriva prima."]), language: "it", modelName: "m")
        let summary = MockLanguageModel(scriptedResponses: ["SUMMARY:\nUna festa.\n\nCHAPTERS:\n00:00  Festa di quartiere\n00:12  Tavoli richiesti"])
        #expect(try await SummaryService(features: .all).summarise(transcript, model: summary).chapters.map(\.start) == [0, 8])
        let chapters = MockLanguageModel(scriptedResponses: ["00:00 Festa di quartiere\n00:12 Tavoli richiesti"])
        #expect(try await SmartChapters.generate(for: transcript, model: chapters, budget: .onDevice).map(\.start) == [0, 8])
    }
}
