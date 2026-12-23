import Foundation
import ParolaCore

/// Compares a model's reply with the words it was given, by rules alone: a dictation goes in without anyone reading it again.
struct ReplyCheck: Sendable {
    /// What a reply got wrong, in the words it was said or written in.
    struct Faults: Equatable, Sendable {
        var missing: [String] = []
        var madeUp: [String] = []
        var bendsMarks = false

        var isEmpty: Bool { missing.isEmpty && madeUp.isEmpty && !bendsMarks }

        var failure: DictationCleanupFailure { missing.isEmpty && madeUp.isEmpty ? .snippetNotKept : .factsNotKept }
    }

    private let said: String
    private let marked: String
    private let facts: StatedFacts
    private let names: [String]
    private let promise: Prompt.Promise
    private let language: String?

    /// `said` is what the model gets, marks included; `names` are words that must come back as they are written. Nil for a prompt that promises nothing.
    init?(of said: String, language: String?, names: [String], promise: Prompt.Promise) {
        guard promise != .nothing else { return nil }
        self.said = MarkedSnippets.withoutMarks(said)
        marked = said
        self.language = language
        self.promise = promise
        facts = StatedFacts(in: self.said, language: language)
        self.names = promise == .everyFact ? names.filter { said.contains($0) && Self.holds(said, $0, caseSensitive: true) } : []
    }

    /// The reply `ask` gives to the text, asked for once more when it got something wrong. Throws when it still does.
    func reply(to prompt: Prompt, from ask: (Prompt, String) async throws -> String?) async throws -> String? {
        guard let first = tidied(try await ask(prompt, marked)) else { return nil }
        let faults = faults(in: first)
        if faults.isEmpty { return first }
        try Task.checkCancellation()
        guard let second = tidied(try await ask(prompt.asked(againAfter: faults), textForAnother(after: first))) else { return nil }
        let left = self.faults(in: second)
        guard left.isEmpty else { throw left.failure }
        return second
    }

    /// A translator that gets a number wrong in words copies it from digits.
    private func textForAnother(after reply: String) -> String {
        guard case .numbers(let target) = promise else { return marked }
        return StatedFacts(in: marked, language: language).writingInDigits(lostIn: StatedFacts(in: reply, language: target)) ?? marked
    }

    func faults(in reply: String) -> Faults {
        let words = MarkedSnippets.withoutMarks(reply)
        var faults = Faults(bendsMarks: !MarkedSnippets.areKept(from: marked, in: reply))
        switch promise {
        case .everyFact:
            let written = StatedFacts(in: words, language: language)
            faults.missing = facts.lost(in: written).map(\.text) + names.filter { !Self.holds(words, $0, caseSensitive: false) }
            faults.madeUp = facts.added(by: written).map(\.text) + Self.placeholders(in: words, notIn: said)
        case .numbers(let target):
            (faults.missing, faults.madeUp) = Self.numbers(of: facts, in: StatedFacts(in: words, language: target))
        case .nothing:
            break
        }
        return faults
    }

    /// The numbers and times a translation lost or made up; its days and months are words like any other.
    static func numbers(of said: StatedFacts, in translation: StatedFacts) -> (missing: [String], madeUp: [String]) {
        let isNumber: (StatedFact) -> Bool = { $0.kind == .number || $0.kind == .time }
        return (said.lost(in: translation).filter(isNumber).map(\.text), said.added(by: translation).filter(isNumber).map(\.text))
    }

    /// "[Your Name]" and its likes, unless they were in the text.
    static func placeholders(in reply: String, notIn said: String) -> [String] {
        reply.matches(of: /[\[<{][^\[\]<>{}\n]{2,40}[\]>}]/).map { String($0.output) }
            .filter { $0.filter(\.isLetter).count > 1 && !said.localizedCaseInsensitiveContains($0) }
    }

    private static func holds(_ text: String, _ name: String, caseSensitive: Bool) -> Bool {
        ReplacementRule(find: name, replace: "", match: .wholeWord, caseSensitive: caseSensitive).compiled()?.hasMatch(in: text) == true
    }

    // MARK: - Lines nobody said

    private func tidied(_ reply: String?) -> String? {
        guard let reply = reply?.trimmingCharacters(in: .whitespacesAndNewlines), !reply.isEmpty else { return nil }
        return promise == .everyFact ? Self.withoutMadeUpLines(reply, said: said) : reply
    }

    /// The reply without the lines a model puts around what was said: a subject, a greeting, "I hope this helps", a signature to fill in. Such a
    /// line holds no word that was said, and the speaker's own first or last words are there without it.
    static func withoutMadeUpLines(_ reply: String, said: String) -> String {
        let words = Set(words(of: said))
        let sentences = said.split { ".!?\n".contains($0) }.map { Self.words(of: String($0)) }.filter { !$0.isEmpty }
        var lines = reply.components(separatedBy: "\n").filter { !$0.allSatisfy(\.isWhitespace) }
        guard lines.count > 1, let opening = sentences.first, let ending = sentences.last else { return reply }
        let greets = opening.prefix(4).contains(where: courtesies.contains), closes = sentences.suffix(2).joined().contains(where: courtesies.contains)

        func isMadeUp(_ line: String, beside rest: String, sentence: [String], wasPolite: Bool) -> Bool {
            let own = Self.words(of: line)
            if let first = own.first, subjects.contains(first), line.contains(":"), !words.contains(first) { return true }
            guard own.count <= 14, !own.contains(where: { words.contains($0) && ($0.count > 3 || own.count <= 6) }),
                  MarkedSnippets.withoutMarks(line) == line, !(wasPolite && own.contains(where: courtesies.contains)) else { return false }
            let there = Set(Self.words(of: rest))
            return sentence.count(where: there.contains) * 2 >= sentence.count
        }
        var kept = reply[...]
        func cut(_ line: String, atStart: Bool) {
            guard let range = kept.range(of: line, options: atStart ? [] : .backwards) else { return }
            kept = atStart ? kept[range.upperBound...] : kept[..<range.lowerBound]
        }
        while lines.count > 1, isMadeUp(lines[0], beside: lines.dropFirst().joined(separator: " "), sentence: opening, wasPolite: greets) {
            cut(lines.removeFirst(), atStart: true)
        }
        while lines.count > 1, isMadeUp(lines[lines.count - 1], beside: lines.dropLast().joined(separator: " "), sentence: ending, wasPolite: closes) {
            cut(lines.removeLast(), atStart: false)
        }
        return kept.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func words(of text: String) -> [String] {
        StatedFacts.folded(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static let subjects: Set = ["subject", "oggetto", "asunto", "objet", "betreff"]
    private static let courtesies: Set = [
        "hi", "hello", "hey", "dear", "morning", "afternoon", "evening", "thanks", "thank", "regards", "sincerely", "cheers", "best",
        "ciao", "salve", "buongiorno", "buonasera", "gentile", "caro", "cara", "grazie", "saluti", "cordialmente", "distinti",
        "hola", "buenos", "buenas", "estimado", "estimada", "querido", "querida", "gracias", "saludos", "saludo", "atentamente", "cordialmente",
        "bonjour", "bonsoir", "salut", "cher", "chere", "madame", "monsieur", "merci", "cordialement", "remercie", "salutations",
        "hallo", "guten", "liebe", "lieber", "geehrte", "geehrter", "danke", "dank", "grussen", "grusse", "gruss",
    ]
}

extension Prompt {
    /// The same prompt after a reply that got something wrong.
    func asked(againAfter faults: ReplyCheck.Faults) -> Prompt {
        func list(_ words: [String]) -> String { words.map { "\"\($0)\"" }.joined(separator: ", ") }
        var lines = ["An earlier reply was wrong."]
        if !faults.missing.isEmpty { lines.append("It changed or left out \(list(faults.missing)): write each of these exactly like that.") }
        if !faults.madeUp.isEmpty { lines.append("It wrote \(list(faults.madeUp)), which the text doesn't say: don't write that.") }
        if faults.bendsMarks { lines.append("It didn't keep every mark: copy each one once, exactly as it is.") }
        var copy = self
        copy.instructions += "\n\n" + lines.joined(separator: " ")
        return copy
    }

    /// The same prompt with the language of the text named, for one that only rewords it: a small model told so in English answers in English.
    public func naming(language: String?) -> Prompt {
        guard promise == .everyFact, let language, let name = Locale(identifier: "en").localizedString(forLanguageCode: language) else { return self }
        var copy = self
        copy.instructions += "\n\nThe text is in \(name). Write in \(name)."
        return copy
    }
}
