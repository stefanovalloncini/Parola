import Testing
@testable import ParolaCore

@Suite("Cohere's loops")
struct CohereLoopsTests {
    private func cut(_ text: String) -> String {
        let words = text.split(separator: " ").enumerated().map { index, word in
            CohereWindows.Word(text: String(word), start: Double(index), end: Double(index) + 0.5, confidence: 1)
        }
        return CohereLoops.cut(words).map(\.text).joined(separator: " ")
    }

    @Test("a loop comes down to one copy and the words around it stay")
    func loopIsCut() {
        #expect(cut("ecco " + Array(repeating: "le", count: 60).joined(separator: " ") + " cose") == "ecco le cose")
        #expect(cut("Il conto è, il conto è, il conto è, il conto è, il conto torna.") == "Il conto è, il conto torna.")
        #expect(cut("Il conto è il conto è il conto è il conto è il conto") == "Il conto è")
        #expect(cut("la la la la la la la la , la , fine") == "la fine")
        #expect(cut(Array(repeating: "le", count: 20).joined(separator: " ")) == "le")
    }

    @Test("someone repeating themselves is left alone")
    func speechStays() {
        for said in ["no, no, no, non è così", "sì sì sì sì, va bene", "piano piano ci arriviamo piano piano", "uno due uno due uno due prova"] {
            #expect(cut(said) == said)
        }
    }

    @Test("the word after a loop keeps its own time")
    func timesStay() {
        let words = (0..<30).map { CohereWindows.Word(text: "le", start: Double($0), end: Double($0) + 0.5, confidence: 1) }
            + [CohereWindows.Word(text: "fine", start: 30, end: 31, confidence: 1)]
        #expect(CohereLoops.cut(words).map(\.start) == [0, 30])
    }
}
