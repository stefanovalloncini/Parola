import Foundation
import os
import Testing
@testable import ParolaCore

/// The words that go to an online model, and how they come back. Every name and number is made up.
@Suite("Personal data and online models")
struct PersonalDataHidingModelTests {
    private static let rules = PersonalDataRules(placeholders: PersonalDataFinderTests.placeholders)

    private static func exchange(people: [String] = ["Giulia Ferri", "Tunde Oyelaran"]) -> PersonalDataExchange {
        PersonalDataExchange(finder: PersonalDataFinderTests.finder(people: people), rules: rules)
    }

    /// Answers with `reply` of what it was sent, and keeps that.
    private struct Echo: LanguageModel {
        let heard = OSAllocatedUnfairLock<[String]>(initialState: [])
        var pieces = 1
        let reply: @Sendable (String) -> String

        func respond(history: [ChatTurn]) async throws -> String {
            heard.withLock { $0 += history.map(\.text) }
            return reply(history.last?.text ?? "")
        }

        func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
            heard.withLock { $0 += history.map(\.text) }
            let text = Array(reply(history.last?.text ?? ""))
            let size = max(1, text.count / pieces)
            return AsyncThrowingStream { continuation in
                for start in stride(from: 0, to: text.count, by: size) { continuation.yield(String(text[start..<min(start + size, text.count)])) }
                continuation.finish()
            }
        }
    }

    private static let said = "Giulia Ferri: chiama Tunde al 347 555 0123 o al 02 5550 1234.\nTunde Oyelaran: scrivi a giulia.ferri@example.com, Giulia."

    @Test("the model sees placeholders alone, and its reply comes back word for word")
    func roundTrip() async throws {
        let echo = Echo { $0 }
        let reply = try await PersonalDataHidingModel(base: echo, exchange: Self.exchange()).respond(history: [ChatTurn(role: .user, text: Self.said)])
        #expect(reply == Self.said)
        let sent = echo.heard.withLock { $0 }.joined()
        for words in ["Giulia", "Ferri", "Tunde", "Oyelaran", "347", "0123", "5550", "example.com"] { #expect(!sent.contains(words), "\(sent)") }
        #expect(sent.contains("[NAME 1]: chiama"))
        #expect(sent.contains("[PHONE 1]") && sent.contains("[PHONE 2]"))
    }

    @Test("a model that changes a placeholder's case, brackets or spacing still gets the words back", arguments: [
        { $0.lowercased() }, { $0.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "") },
        { $0.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]") },
        { $0.replacingOccurrences(of: "E-MAIL ", with: "EMAIL_").replacingOccurrences(of: "NAME ", with: "Name_") },
    ] as [@Sendable (String) -> String])
    func changedPlaceholders(_ change: @escaping @Sendable (String) -> String) async throws {
        let model = PersonalDataHidingModel(base: Echo(reply: change), exchange: Self.exchange())
        let reply = try await model.respond(history: [ChatTurn(role: .user, text: Self.said)])
        for words in ["Giulia Ferri", "Tunde Oyelaran", "347 555 0123", "02 5550 1234", "giulia.ferri@example.com"] {
            #expect(reply.contains(words), "\(words) is missing from: \(reply)")
        }
        #expect(!reply.contains("NAME") && !reply.contains("name "))
    }

    @Test("a dropped placeholder leaves the rest right, and one the model made up stays as it wrote it")
    func droppedAndInvented() async throws {
        let model = PersonalDataHidingModel(base: Echo { _ in "[NAME 2] calls [NAME 9] and [NAME 1's] office." }, exchange: Self.exchange())
        let reply = try await model.respond(history: [ChatTurn(role: .user, text: Self.said)])
        #expect(reply == "Tunde calls [NAME 9] and Giulia Ferri's office.")
    }

    @Test("a streamed reply gets its words back wherever it is cut", arguments: [1, 7, 40, 400])
    func streamed(_ pieces: Int) async throws {
        let model = PersonalDataHidingModel(base: Echo(pieces: pieces) { $0 }, exchange: Self.exchange())
        var reply = ""
        for try await piece in model.stream(history: [ChatTurn(role: .user, text: Self.said)]) {
            #expect(!piece.contains("[NAME"))
            reply += piece
        }
        #expect(reply == Self.said)
    }

    @Test("words keep their placeholder from one turn to the next, and one already in the text is nobody else's")
    func acrossTurns() async {
        let exchange = Self.exchange()
        let first = await exchange.hiding(["[NAME 1] called Giulia Ferri."])[0]
        let second = await exchange.hiding(["Tunde Oyelaran answered Giulia Ferri."])[0]
        #expect(first == "[NAME 1] called [NAME 2].")
        #expect(second == "[NAME 3] answered [NAME 2].")
        #expect(exchange.restoring(first) == "[NAME 1] called Giulia Ferri.")
    }

    @Test("what the instructions held is hidden in a question that says nothing about it")
    func seenBefore() async {
        let exchange = Self.exchange(people: [])
        _ = await exchange.instructions("Zorana Kovac: my phone number is 45 50 19 28.\nZorana Kovac: call me Zorana.")
        let question = await exchange.hiding(["does 45501928 belong to Kovac?"])[0]
        #expect(!question.contains("45501928") && !question.contains("Kovac"), "\(question)")
    }

    @Test("a transcript that goes out in parts is hidden with what its other parts say")
    func laterParts() async {
        let transcript = Transcript(
            segments: ["Parla sempre Kovacic.", "Chiamala al 347 55", "50 123.", "Mi chiamo Zorana Kovacic."].enumerated().map {
                TranscriptSegment(id: $0.offset, start: Double($0.offset), end: Double($0.offset) + 1, text: $0.element)
            },
            language: "it", modelName: ""
        )
        let finder = PersonalDataFinderTests.finder()
        let whole = await finder.search(PersonalDataContent(transcript: transcript)).mask()
        let exchange = PersonalDataExchange(finder: finder, rules: whole.rules, after: whole)
        let window = await exchange.hiding(["00:01  Voce: Parla sempre Kovacic.\n00:02  Voce: Chiamala al 347 55\n00:03  Voce: 50 123.\n"])[0]
        #expect(!window.contains("Kovacic") && !window.contains("347 55") && !window.contains("50 123"), "\(window)")
    }

    @Test("names in lower case are hidden in a question, in a title Ask Library quotes and in a transcript without capitals")
    func lowercase() async {
        let exchange = Self.exchange(people: ["Giulia Ferretti", "Adaeze Okonkwo"])
        let passages = LibraryPassages.header + "[1] chiamata con ferretti — 2026-12-20, 00:12\n" + (0..<9).map { "ne parla okonkwo nel punto \($0)" }.joined(separator: "\n")
        let texts = await exchange.hiding([passages, "what did okonkwo say to Marco?", "Cosa ha detto ferretti?"])
        for text in texts { #expect(!text.contains("ferretti") && !text.contains("okonkwo"), "\(text)") }
        #expect(exchange.restoring(texts[2]) == "Cosa ha detto ferretti?")
    }

    @Test("a model that translates the label or puts two numbers in one pair of brackets still gets the words back")
    func translatedLabels() async throws {
        let model = PersonalDataHidingModel(base: Echo { _ in "[NOME 1] e [NAME 1/2]." }, exchange: Self.exchange())
        let reply = try await model.respond(history: [ChatTurn(role: .user, text: Self.said)])
        #expect(reply == "Giulia Ferri e Giulia Ferri/Tunde.")
    }

    @Test("the instructions are hidden too, since chat puts the transcript in them")
    func instructions() async {
        let instructions = await Self.exchange().instructions("Answer from this transcript.\nGiulia Ferri: il numero è 347 555 0123.")
        #expect(!instructions.contains("Giulia") && !instructions.contains("0123"))
        #expect(instructions.hasPrefix("Answer from this transcript.\n[NAME 1]:"))
    }
}
