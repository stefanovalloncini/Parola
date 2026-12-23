import Foundation
import Testing
@testable import ParolaCore
@testable import ParolaDictation

@Suite("A reply is checked against what was said")
struct ReplyCheckTests {
    /// Gives its replies in turn and keeps the instructions it got.
    private actor Model {
        private var replies: [String]
        private(set) var asked: [String] = []
        init(_ replies: [String]) { self.replies = replies }
        func reply(to prompt: Prompt) -> String {
            asked.append(prompt.instructions)
            return replies.count > 1 ? replies.removeFirst() : replies[0]
        }
    }

    private static let email = Prompt.email
    private static let professional = Prompt.builtIns.first { $0.name == "Professional tone" }!

    private func process(
        _ words: String, language: String? = "en", prompt: Prompt = email, names: [String] = [], replies: [String]
    ) async -> (result: ProcessedText, asked: [String]) {
        let model = Model(replies)
        var processor = PromptDictationProcessor(defaultPrompt: prompt, language: language, cleanupRunner: { prompt, _ in await model.reply(to: prompt) })
        processor.names = names
        return (await processor.processReporting(words), await model.asked)
    }

    @Test("a changed fact is asked for once more, by its name, and the second reply goes in")
    func asksOnceMore() async {
        let out = await process("Can we do half past five instead?", replies: ["Could we do 3:30 PM instead?", "Could we do half past five instead?"])
        #expect(out.result.text == "Could we do half past five instead?")
        #expect(out.result.cleanedUp)
        #expect(out.asked.count == 2)
        #expect(out.asked.last?.contains("\"half past five\"") == true)
        #expect(out.asked.last?.contains("\"3:30\"") == true)
        #expect(out.asked.last?.localizedCaseInsensitiveContains("reply") == false, "a model told of its first reply writes about it")
    }

    @Test("when the second reply is wrong too, the words go in as spoken and the reason is given", arguments: [
        ("Can we do half past five instead?", "Could we do 3:30 PM instead?"),
        ("Ask him to call me back.", "Ask [Name] to call me back."),
        ("The invoice is for Studio Rossi.", "The invoice is for the studio."),
    ])
    func goesInAsSpoken(words: String, reply: String) async {
        let out = await process(words, names: ["Studio Rossi", "Lucia"], replies: [reply])
        #expect(out.result == ProcessedText(text: words, cleanupFailure: .factsNotKept))
        #expect(out.asked.count == 2)
    }

    @Test("a subject, a greeting or a closing nobody said is left out without asking again; what was said stays")
    func madeUpLines() async {
        let bare = "The laptop froze again and I need it back by Friday."
        let dressed = await process(bare, replies: ["**Subject: Laptop**\n\nDear Sir,\n\n\(bare)\n\nBest regards,\n[Your Name]"])
        #expect(dressed.result.text == bare)
        #expect(dressed.asked.count == 1)

        let whole = "Hi Laura,\n\nSubject to rain we meet at noon.\n\nCheers,\nPeter"
        #expect(await process("Hi Laura, subject to rain we meet at noon. Thanks, Peter.", replies: [whole]).result.text == whole)
    }

    @Test("Email puts a greeting and a closing that were said on lines of their own and changes no word", arguments: [
        ("Hi Laura, can we meet at noon? Thanks, Peter.", "Hi Laura,\n\nCan we meet at noon?\n\nThanks,\nPeter"),
        ("Hola, Carmen. No puedo ir. Gracias.", "Hola, Carmen.\n\nNo puedo ir.\n\nGracias."),
        ("Guten Tag Frau Berger, das Regal fehlt. Viele Grüße, Tobias Lang.", "Guten Tag Frau Berger,\n\ndas Regal fehlt.\n\nViele Grüße,\nTobias Lang"),
        ("Dear is what the shop is. Thanks to Peter it closed.", "Dear is what the shop is. Thanks to Peter it closed."),
        ("Tell him no.", "Tell him no."),
    ])
    func layout(words: String, email: String) async {
        #expect(await process(words, language: nil, replies: [words]).result.text == email)
    }

    @Test("a prompt someone wrote, or one that picks and sums up, may leave out and change what it likes")
    func otherPrompts() async {
        for prompt in [Prompt(name: "Mine", instructions: "In dollars."), Prompt.builtIns.first { $0.name == "Extract questions" }!] {
            let out = await process("It costs fifty euros.", prompt: prompt, replies: ["$54"])
            #expect(out.result.text == "$54")
            #expect(out.asked.count == 1)
        }
    }

    @Test("the model is told the language the words are in, also when another one is set")
    func namesTheLanguage() async {
        let words = "Il treno parte alle otto meno un quarto dal binario quattro."
        for language in ["it", "en", nil] {
            let out = await process(words, language: language, replies: [words])
            #expect(out.asked.first?.hasSuffix("Write in Italian.") == true)
            #expect(out.result.cleanedUp)
        }
    }

    @Test("a saved prompt's rewrite of a selection is kept, with what is still wrong in it to look at")
    func rewritesAreKept() async throws {
        let selection = "The guys start on the ninth and it costs four thousand three hundred and fifty."
        let request = DictationEditRequest(prompt: Self.professional, selection: selection)
        let wrong = "Work begins on the ninth of May. The cost is four thousand three hundred and fifty."
        let right = "Work begins on the ninth. The cost is four thousand three hundred and fifty."

        let mended = Model([wrong, right])
        #expect(try await request.reply { prompt, _ in await mended.reply(to: prompt) } == .init(text: right))
        #expect(await mended.asked.last?.contains("\"May\"") == true)

        let stubborn = Model([wrong])
        #expect(try await request.reply { prompt, _ in await stubborn.reply(to: prompt) } == .init(text: wrong, doubts: ["May"]))
        #expect(await stubborn.asked.count == 2)

        let shorter = Model(["Work begins on the ninth."])
        #expect(try await request.reply { prompt, _ in await shorter.reply(to: prompt) }.doubts.isEmpty)
    }

    @Test("a translation that changes a number never goes in, whoever wrote it")
    func translatedNumbers() async {
        let words = "Ci vediamo alle otto meno un quarto davanti alla stazione."
        func processor(_ pair: DictationTranslation.Pair, prompt: Prompt? = nil, reply: String = "") -> PromptDictationProcessor {
            var processor = PromptDictationProcessor(defaultPrompt: prompt, language: "it", cleanupRunner: { _, _ in reply })
            processor.translation = DictationTranslation(target: "en", targetName: "English", spoken: "it", pair: { _ in pair })
            return processor
        }
        let copies: DictationTranslation.Translate = { texts in
            texts.map { $0.contains("7:45") ? "See you at 7:45 in front of the station." : "See you at a quarter past eight in front of the station." }
        }
        #expect(await processor(.ready(copies)).processReporting(words).text == "See you at 7:45 in front of the station.")
        let right = "See you at a quarter to eight in front of the station.", wrong = "See you at a quarter past eight in front of the station."
        let changed = ProcessedText(text: words, cleanupFailure: .notTranslated(.numbersNotKept))
        #expect(await processor(.ready { _ in [right] }).processReporting(words).text == right)
        #expect(await processor(.ready { _ in [wrong] }).processReporting(words) == changed)
        #expect(await processor(.notInstalled, prompt: Self.email, reply: right).processReporting(words).text == right)
        #expect(await processor(.notInstalled, prompt: Self.email, reply: wrong).processReporting(words) == changed)
    }

    @Test("an edit by voice may change what the instruction speaks of and nothing else", arguments: [
        ("make it Thursday", "See you on Thursday at half past five, bring 20 copies.", true),
        ("make it an hour later", "See you on Tuesday at half past six, bring 20 copies.", true),
        ("shorter", "Tuesday, 20 copies.", true),
        ("in Italian", "Ci vediamo martedì alle 17:30, porta 20 copie.", true),
        ("make it Thursday", "See you on Thursday at half past three, bring 20 copies.", false),
        ("more formal", "I look forward to seeing you on Tuesday at 3:30 PM with 20 copies.", false),
        ("more formal", "Dear [Name], I look forward to seeing you on Tuesday at 5:30 PM with 20 copies.", false),
    ])
    func edits(instruction: String, reply: String, isAsked: Bool) async throws {
        let request = DictationEditRequest(instruction: instruction, selection: "See you on Tuesday at half past five, bring 20 copies.")
        let model = Model([reply])
        if isAsked {
            #expect(try await request.reply(language: "en") { prompt, _ in await model.reply(to: prompt) }.text == reply)
            #expect(await model.asked.count == 1)
        } else {
            await #expect(throws: DictationCleanupFailure.factsNotKept) { try await request.reply(language: "en") { prompt, _ in await model.reply(to: prompt) } }
            #expect(await model.asked.count == 2)
        }
    }
}
