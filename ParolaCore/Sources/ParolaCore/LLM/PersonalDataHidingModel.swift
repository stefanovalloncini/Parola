import Foundation
import os

/// Which placeholder stands for which words in one exchange with an online model. Unlike an export's, every placeholder is numbered and
/// stands for one way of writing something, so the reply gets back exactly the words that were taken out.
public final class PersonalDataExchange: Sendable {
    private struct Ledger {
        var numbers: [String: Int] = [:]
        var forms: [String: [String]] = [:]
        var placeholders: [String: String] = [:]
        /// The words behind a placeholder, by its kind and its number with its letter.
        var words: [String: String] = [:]
        var nextNumber: [PersonalDataKind: Int] = [:]
        /// What the texts so far held: a number the instructions call a phone is one in a question too.
        var seen: PersonalDataMask?
    }

    private let finder: PersonalDataFinder
    private let labels: PersonalDataPlaceholders
    private let ledger = OSAllocatedUnfairLock(initialState: Ledger())
    private let bracketed: PersonalDataPattern
    private let bare: PersonalDataPattern
    private let kindsByLabel: [String: PersonalDataKind]
    /// No placeholder a reply writes is longer, brackets and escapes included.
    let longestPlaceholder: Int

    /// `transcript` is what a search of the whole transcript found, when the exchange is about one: it goes out in parts, and one part can
    /// say who another part names.
    public convenience init(rules: PersonalDataRules, people: [String] = [], after transcript: PersonalDataMask? = nil) {
        self.init(finder: PersonalDataFinder(rules: rules, people: people), rules: rules, after: transcript)
    }

    init(finder: PersonalDataFinder, rules: PersonalDataRules, after transcript: PersonalDataMask? = nil) {
        self.finder = finder
        labels = rules.placeholders
        ledger.withLock { $0.seen = transcript }
        // A model that answers in another language may translate the label too.
        let all = PersonalDataKind.allCases.flatMap { kind in
            ([rules.placeholders.label(kind)] + (Self.translatedLabels[kind] ?? [])).map { (label: $0, kind: kind) }
        }
        kindsByLabel = Dictionary(all.map { (Self.plain($0.label), $0.kind) }, uniquingKeysWith: { first, _ in first })
        longestPlaceholder = (all.map(\.label.count).max() ?? 0) + 24
        // A model drops an accent or a hyphen as easily as it changes the case.
        let anyLabel = Set(all.flatMap { [$0.label, PersonalDataNames.folded($0.label)] }).sorted { $0.count > $1.count }
            .map { $0.split { !$0.isLetter && !$0.isNumber }.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"[^\p{L}\p{N}\n]{0,3}"#) }
            .joined(separator: "|")
        let number = #"[\s_#:\-]{0,3}(\d{1,5})([a-z]{0,2})(?![\p{L}\p{N}])"#
        bracketed = PersonalDataPattern(
            #"\\?[\[【]\s*("# + anyLabel + ")" + number + #"(['’]?s?)((?:\s*[/,&+]\s*\d{1,5}[a-z]{0,2}(?![\p{L}\p{N}]))*)\s*(?:\\?[\]】])?"#
        )
        // Without its brackets only the exact words count, or "Name 1": "phone 2" and "card 1" are ordinary English.
        let exact = (PersonalDataKind.allCases.map(rules.placeholders.label) + [rules.placeholders.label(.name).capitalized]).map { NSRegularExpression.escapedPattern(for: $0) }
        bare = PersonalDataPattern(
            #"(?<![\p{L}\p{N}])("# + exact.joined(separator: "|") + ")" + number + #"()()\s*(?:\\?[\]】])?"#, caseSensitive: true
        )
    }

    /// The labels of a placeholder in the app's five languages.
    private static let translatedLabels: [PersonalDataKind: [String]] = [
        .name: ["NAME", "NOMBRE", "NOM", "NOME"], .phone: ["PHONE", "TELEFON", "TELÉFONO", "TÉLÉPHONE", "TELEFONO"],
        .email: ["E-MAIL", "CORREO"], .address: ["ADDRESS", "ADRESSE", "DIRECCIÓN", "INDIRIZZO"],
        .card: ["CARD", "KARTE", "TARJETA", "CARTE", "CARTA"], .iban: ["IBAN"],
        .idNumber: ["ID NUMBER", "ID-NUMMER", "NÚMERO DE IDENTIDAD", "NUMÉRO D’IDENTITÉ", "CODICE PERSONALE"],
        .word: ["HIDDEN", "VERBORGEN", "OCULTO", "MASQUÉ", "NASCOSTO"],
    ]

    private static func plain(_ label: String) -> String {
        PersonalDataNames.folded(label).filter { $0.isLetter || $0.isNumber }
    }

    /// The instructions a model of this exchange is built with: hidden like the rest, and with a word on what the placeholders are.
    public func instructions(_ instructions: String) async -> String {
        await hiding([instructions])[0] + "\n\n" + note
    }

    private var note: String {
        "Text in square brackets such as \(labels.text(.name, number: 1)) or \(labels.text(.phone, number: 2)) stands for a detail that was "
            + "taken out before it reached you. A letter after the number, as in \(labels.text(.name, number: 1, form: 1)), marks another way of "
            + "writing the same detail. Wherever your answer needs one, copy it exactly, brackets and number included. Never guess what it stands for."
    }

    /// The texts with a placeholder for everything found in them, the same one as before for words seen before.
    public func hiding(_ texts: [String]) async -> [String] {
        var content = PersonalDataContent(texts: texts)
        content.isPrompt = true
        let mask = await finder.search(content, after: ledger.withLock { $0.seen }).mask()
        return ledger.withLock { ledger in
            ledger.seen = mask
            for text in texts { reserve(in: text, &ledger) }
            return texts.map { text in
                let chain = PersonalDataChain([text], isPrompt: true)
                return chain.replacing(mask.matches(in: chain)) { match, words in placeholder(for: match, words: words, &ledger) }[0]
            }
        }
    }

    /// A text can hold a placeholder of its own, as a hidden export opened again does: its number is never given to anything else.
    private func reserve(in text: String, _ ledger: inout Ledger) {
        for found in occurrences(in: PersonalDataText(text), of: bracketed) where ledger.words[found.key] == nil {
            ledger.nextNumber[found.kind] = max(ledger.nextNumber[found.kind] ?? 1, found.number + 1)
        }
    }

    private func placeholder(for match: PersonalDataMatch, words: String, _ ledger: inout Ledger) -> String {
        if let known = ledger.placeholders["\(match.id)|\(words)"] { return known }
        let number = ledger.numbers[match.id] ?? ledger.nextNumber[match.kind] ?? 1
        if ledger.numbers[match.id] == nil {
            ledger.numbers[match.id] = number
            ledger.nextNumber[match.kind] = number + 1
        }
        let form = ledger.forms[match.id]?.count ?? 0
        ledger.forms[match.id, default: []].append(words)
        let placeholder = labels.text(match.kind, number: number, form: form)
        ledger.placeholders["\(match.id)|\(words)"] = placeholder
        ledger.words[Self.key(match.kind, number, PersonalDataPlaceholders.formSuffix(form))] = words
        return placeholder
    }

    private static func key(_ kind: PersonalDataKind, _ number: Int, _ letter: String) -> String { "\(kind.rawValue) \(number)\(letter)" }

    // MARK: - The reply

    private struct Occurrence {
        var range: Range<Int>
        var kind: PersonalDataKind
        var number: Int
        var letter: String
        var ending: String
        /// The other numbers in the same brackets, as in [NAME 1/2].
        var others: String
        var key: String { PersonalDataExchange.key(kind, number, letter) }
    }

    private func occurrences(in text: PersonalDataText, of pattern: PersonalDataPattern) -> [Occurrence] {
        pattern.matches(in: text).compactMap { match in
            guard let range = Range(match.range), let label = Range(match.range(at: 1)), let digits = Range(match.range(at: 2)),
                  let letter = Range(match.range(at: 3)), let ending = Range(match.range(at: 4)), let others = Range(match.range(at: 5)),
                  let kind = kindsByLabel[Self.plain(text.substring(label))], let number = Int(text.substring(digits)) else { return nil }
            return Occurrence(
                range: range, kind: kind, number: number, letter: text.substring(letter).lowercased(), ending: text.substring(ending),
                others: text.substring(others)
            )
        }
    }

    /// The reply with the words back in the place of their placeholders, however the model wrote those: in another case, without an accent,
    /// a bracket or its letter. One this exchange never gave out stays as it is.
    public func restoring(_ reply: String) -> String { restored(reply).text }

    /// `cut` is where the reply can be cut so that no placeholder found in it is split.
    private func restored(_ reply: String, upTo limit: Int? = nil) -> (text: String, cut: Int) {
        let text = PersonalDataText(reply)
        let words = ledger.withLock { $0.words }
        guard !words.isEmpty else { return (reply, text.length) }
        var found = occurrences(in: text, of: bracketed)
        found += occurrences(in: text, of: bare).filter { one in !found.contains { $0.range.overlaps(one.range) } }
        var cut = limit ?? text.length
        for one in found where one.range.lowerBound < cut && one.range.upperBound > cut { cut = one.range.lowerBound }
        let result = NSMutableString(string: text.substring(0..<cut))
        for one in found.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) where one.range.upperBound <= cut {
            guard let original = words[one.key] ?? words[Self.key(one.kind, one.number, "")] else { continue }
            let trailing = text.substring(one.range).reversed().prefix { $0.isWhitespace }
            result.replaceCharacters(
                in: NSRange(location: one.range.lowerBound, length: one.range.count), with: original + one.ending + Self.restoring(one.others, of: one.kind, from: words) + String(trailing.reversed())
            )
        }
        return (result as String, cut)
    }

    private static let otherNumber = PersonalDataPattern(#"(\d{1,5})([a-z]{0,2})"#)

    private static func restoring(_ others: String, of kind: PersonalDataKind, from words: [String: String]) -> String {
        let result = NSMutableString(string: others)
        for match in otherNumber.matches(in: PersonalDataText(others)).reversed() {
            guard let number = Int((others as NSString).substring(with: match.range(at: 1))) else { continue }
            let letter = (others as NSString).substring(with: match.range(at: 2)).lowercased()
            guard let original = words[key(kind, number, letter)] ?? words[key(kind, number, "")] else { continue }
            result.replaceCharacters(in: match.range, with: original)
        }
        return result as String
    }

    /// Gives the words back in a reply that arrives in pieces, which can cut a placeholder anywhere: the end of what has come waits until
    /// more of it is there.
    struct Stream {
        let exchange: PersonalDataExchange
        private var waiting = ""

        init(_ exchange: PersonalDataExchange) {
            self.exchange = exchange
        }

        mutating func take(_ piece: String) -> String {
            waiting += piece
            let ready = waiting.dropLast(exchange.longestPlaceholder)
            guard !ready.isEmpty else { return "" }
            let (text, cut) = exchange.restored(waiting, upTo: ready.utf16.count)
            waiting = String(waiting[String.Index(utf16Offset: cut, in: waiting)...])
            return text
        }

        mutating func finish() -> String {
            defer { waiting = "" }
            return exchange.restoring(waiting)
        }
    }
}

/// An online model that never sees personal data: what it is sent carries placeholders, and its reply gets the words back on this device.
public struct PersonalDataHidingModel: LanguageModel {
    private let base: any LanguageModel
    private let exchange: PersonalDataExchange

    /// `base` was built with instructions `exchange` made.
    public init(base: any LanguageModel, exchange: PersonalDataExchange) {
        self.base = base
        self.exchange = exchange
    }

    private static func hidden(_ history: [ChatTurn], by exchange: PersonalDataExchange) async -> [ChatTurn] {
        let texts = await exchange.hiding(history.map(\.text))
        return zip(history, texts).map { ChatTurn(role: $0.role, text: $1) }
    }

    public func respond(history: [ChatTurn]) async throws -> String {
        exchange.restoring(try await base.respond(history: await Self.hidden(history, by: exchange)))
    }

    public func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { [base, exchange] in
                do {
                    let hidden = await Self.hidden(history, by: exchange)
                    try Task.checkCancellation()
                    var reply = PersonalDataExchange.Stream(exchange)
                    do {
                        for try await piece in base.stream(history: hidden) {
                            let text = reply.take(piece)
                            if !text.isEmpty { continuation.yield(text) }
                        }
                    } catch {
                        // What came before the reply broke off is still shown, so it gets its words back as well.
                        let rest = reply.finish()
                        if !rest.isEmpty { continuation.yield(rest) }
                        throw error
                    }
                    let rest = reply.finish()
                    if !rest.isEmpty { continuation.yield(rest) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
