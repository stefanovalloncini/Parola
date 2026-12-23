import Foundation
import ParolaCore

/// An edit by voice as History keeps it: the spoken instruction and the text it replaced, empty when it wrote new text at the cursor.
public struct DictationEdit: Codable, Sendable, Equatable {
    public var instruction: String
    public var original: String

    public init(instruction: String, original: String) {
        self.instruction = instruction
        self.original = original
    }

    /// `result` trimmed, with the whitespace that led and trailed `original` put back, so an indented or newline-ended selection keeps its shape.
    public static func result(_ result: String, shapedLike original: String) -> String {
        let core = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else { return "" }
        let leading = original.prefix { $0.isWhitespace }
        let rest = original.dropFirst(leading.count)
        let trailing = rest.reversed().prefix { $0.isWhitespace }
        return String(leading) + core + String(trailing.reversed())
    }
}

/// What an edit asks a model: an instruction applied to the selected text, or, with nothing selected, new text written from the instruction.
public struct DictationEditRequest: Sendable, Equatable {
    public let instruction: String
    public let selection: String?
    public let prompt: Prompt
    /// What the prompt promises of the selection; nil for a spoken instruction, which may ask for any change.
    private let promise: Prompt.Promise?

    private static let replyRule = "Reply with the resulting text only: no introduction, no quotes around it, no notes."

    /// A spoken instruction. A blank selection counts as nothing selected.
    public init(instruction: String, selection: String?) {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = selection.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        self.instruction = trimmed
        self.selection = selected
        self.promise = nil
        if selected != nil {
            self.prompt = Prompt(
                name: trimmed,
                instructions: """
                You edit text for the user. Apply this instruction to the text in the input: "\(trimmed)". \
                Keep the text's language and formatting unless the instruction asks to change them. \(Self.replyRule)
                """
            )
        } else {
            self.prompt = Prompt(
                name: trimmed,
                instructions: """
                You write text the user will paste where they are typing. Write what their message asks for, \
                in the language of the message unless it asks for another. \(Self.replyRule)
                """,
                useSystemInstructions: false
            )
        }
    }

    /// A saved prompt run on the selected text.
    public init(prompt saved: Prompt, selection: String) {
        self.instruction = saved.name
        self.selection = selection
        self.promise = saved.promise
        var prompt = saved.naming(language: StatedFacts.language(of: selection))
        prompt.instructions += "\n\n" + Self.replyRule
        prompt.useSystemInstructions = true
        self.prompt = prompt
    }

    public var isWriting: Bool { selection == nil }

    /// What the model reads: the selection, or the instruction itself when there is nothing to edit.
    public var input: String { selection ?? instruction }

    /// The edited text, with what a person should look at in it.
    public struct Reply: Sendable, Equatable {
        public var text: String
        /// What the text it replaces says otherwise or not at all. Only a saved prompt leaves any.
        public var doubts: [String] = []
    }

    /// The edited text `ask` gives, asked for once more when it changed a number, a day, a link or an address nobody asked to change. When the
    /// second one did too, a spoken edit throws ``DictationCleanupFailure/factsNotKept``, and a saved prompt, picked to rewrite the text, keeps
    /// its rewrite and says what to look at. `language` is the one spoken, for a text too short to tell its own.
    public func reply(language: String? = nil, from ask: (_ prompt: Prompt, _ input: String) async throws -> String) async throws -> Reply {
        guard let selection else { return Reply(text: try await ask(prompt, input)) }
        let own = StatedFacts.language(of: selection, expecting: language)
        if let promise {
            guard let check = ReplyCheck(of: selection, language: own, names: [], promise: promise) else {
                return Reply(text: try await ask(prompt, selection))
            }
            guard let best = try await check.best(for: prompt, from: ask) else { return Reply(text: "") }
            return Reply(text: best.text, doubts: best.faults.madeUp + best.faults.missing)
        }
        let first = try await ask(prompt, selection)
        let changed = unasked(in: first, of: selection, language: own, spoken: language)
        if changed.isEmpty { return Reply(text: first) }
        try Task.checkCancellation()
        // An edit that translates gets the numbers in digits, which a model copies where it gets words wrong.
        let written = StatedFacts.language(of: first, expecting: own)
        let digits = written == own ? nil : StatedFacts(in: selection, language: own).writingInDigits(lostIn: StatedFacts(in: first, language: written))
        let second = try await ask(prompt.asked(againAfter: [], madeUp: changed), digits ?? selection)
        guard unasked(in: second, of: selection, language: own, spoken: language).isEmpty else { throw DictationCleanupFailure.factsNotKept }
        return Reply(text: second)
    }

    /// What the edited text states that neither the selection nor the instruction does. What an edit leaves out isn't in it: most are asked to shorten.
    private func unasked(in reply: String, of selection: String, language: String?, spoken: String?) -> [String] {
        let edited = StatedFacts(in: reply, language: StatedFacts.language(of: reply, expecting: language))
        let asked = StatedFacts(in: instruction, language: StatedFacts.language(of: instruction, expecting: spoken))
        let mayChange = Self.changeable(by: instruction, stating: asked.kinds)
        let fresh = Set(asked.added(by: edited).map(\.text))
        return StatedFacts(in: selection, language: language).added(by: edited)
            .filter { !mayChange.contains($0.kind) && (fresh.contains($0.text) || !asked.readsWords) }.map(\.text)
            + ReplyCheck.placeholders(in: reply, notIn: selection + "\n" + instruction)
    }

    /// "Make it Thursday" may change a day and not an hour; one that names a number, or asks to count, move or convert, may change them all.
    private static func changeable(by instruction: String, stating kinds: Set<StatedFact.Kind>) -> Set<StatedFact.Kind> {
        let words = StatedFacts.folded(instruction).split { !$0.isLetter }
        if !kinds.isDisjoint(with: [.number, .time, .unit]) || words.contains(where: figures.contains) {
            return [.number, .time, .unit, .month, .weekday]
        }
        return kinds.isDisjoint(with: [.month, .weekday]) ? [] : [.month, .weekday]
    }

    /// Words about numbers, amounts and time in the five languages.
    private static let figures = Set("""
    number numbers count total sum calculate compute convert price prices amount amounts cost costs hour hours minute minutes time times date \
    dates day days week weeks month months year years earlier later tomorrow today half double percent currency round digit digits figures \
    numero numeri conta totale somma calcola converti prezzo prezzi importo importi costo costi ora ore minuto minuti orario orari data date \
    giorno giorni settimana settimane mese mesi anno anni prima dopo domani oggi meta doppio raddoppia dimezza valuta arrotonda cifre anticipa \
    posticipa sposta numeros cuenta suma calcula convierte precio precios importes coste hora horas minutos fecha fechas dia dias semana semanas \
    mes meses ano anos antes despues manana hoy mitad doble duplica moneda redondea cifras nombre nombres chiffres compte somme calcule \
    convertis prix montant montants cout heure heures date dates jour jours semaine semaines mois annee annees avant apres demain moitie \
    double devise arrondis zahl zahlen zahle summe gesamt berechne preis preise betrag betrage kosten stunde stunden uhr uhrzeit datum tag \
    tage woche wochen monat monate jahr jahre fruher spater morgen heute halfte halbiere verdopple wahrung runde ziffern verschiebe
    """.split { $0 == " " || $0 == "\n" })

    /// Whether the instructions and the input fit the model's window, and the edited text fits its answer.
    public func fits(_ budget: TokenBudget) -> Bool {
        let message = PromptRunner.buildUserMessage(for: prompt, text: input)
        guard budget.estimate(prompt.instructions) + budget.estimate(message) <= budget.tokens else { return false }
        guard let selection else { return true }
        return budget.estimate(selection) <= budget.answerTokens
    }

    /// The model the edit runs on: the clean-up's own when the request fits it, else the online service the user chose for clean-up when that one fits; nil when neither does.
    public func model(
        preferred: LanguageModelProviderChoice,
        cloud: LanguageModelProviderChoice?,
        budget: (LanguageModelProviderChoice) -> TokenBudget
    ) -> LanguageModelProviderChoice? {
        if fits(budget(preferred)) { return preferred }
        if let cloud, cloud != preferred, cloud.isRemote, fits(budget(cloud)) { return cloud }
        return nil
    }
}
