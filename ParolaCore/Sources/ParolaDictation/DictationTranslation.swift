import Foundation
import NaturalLanguage
import ParolaCore

/// Puts a take's words into another language before they go in: all of them, or none.
public struct DictationTranslation: Sendable {
    /// Translates each text, nil for one that didn't come back.
    public typealias Translate = @Sendable ([String]) async throws -> [String?]

    /// What this Mac's own translator can do for a pair of languages.
    public enum Pair: Sendable {
        case ready(Translate)
        case notInstalled
        case unsupported
    }

    /// The language the words go into, as a code.
    public let target: String
    /// Its name in English, for a model asked to write in it.
    public let targetName: String
    /// The language the take was heard in, when one was set.
    public let spoken: String?
    /// The languages the person is likely to speak, for a take whose language nothing else tells.
    public let likely: [String]
    public let pair: @Sendable (_ source: String) async -> Pair
    /// Words that stay as they are written wherever they are said, such as names.
    public var kept: [String] = []
    /// The words without what was said to Parola, such as a send word at the end; nil when nothing else was said.
    public var withoutOrders: @Sendable (String) -> String?

    public init(
        target: String, targetName: String, spoken: String? = nil, likely: [String] = [], withoutOrders: @escaping @Sendable (String) -> String? = { $0 },
        pair: @escaping @Sendable (_ source: String) async -> Pair
    ) {
        self.target = target
        self.targetName = targetName
        self.spoken = spoken
        self.likely = likely
        self.withoutOrders = withoutOrders
        self.pair = pair
    }

    private static let certainty = 0.9
    private static let lettersToTell = 12

    /// The language to translate `words` from, `ruled` being the one an app or a site sets; nil when they are in the target already or hold no words.
    func source(of words: String, ruled: String?) -> String? {
        guard words.contains(where: \.isLetter) else { return nil }
        if let language = ruled ?? spoken {
            guard !InstalledPairTranslator.sameLanguage(language, target), !isInTarget(words, ratherThan: language) else { return nil }
            return language
        }
        guard let code = guess(words), !InstalledPairTranslator.sameLanguage(code, target) else { return nil }
        return code
    }

    /// A word or two can pass for almost any language, so an unsure guess is made again among the likely ones.
    private func guess(_ words: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(words)
        if let (language, probability) = recognizer.languageHypotheses(withMaximum: 1).first, probability >= 0.5 {
            return String(language.rawValue.prefix(2))
        }
        let among = NLLanguageRecognizer()
        among.languageConstraints = Array(Set((likely + [target]).flatMap(Self.recognized)))
        among.processString(words)
        return among.dominantLanguage.map { String($0.rawValue.prefix(2)) }
    }

    /// Whether `words` are clearly in the target and not in `source`.
    func isInTarget(_ words: String, ratherThan source: String) -> Bool {
        words.filter(\.isLetter).count >= Self.lettersToTell && Self.likelihood(of: target, against: source, in: words) >= Self.certainty
    }

    /// Whether no sentence of a model's `reply` is still in `source`.
    func isWhollyTranslated(_ reply: String, from source: String) -> Bool {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = reply
        return tokenizer.tokens(for: reply.startIndex..<reply.endIndex).allSatisfy { range in
            let sentence = String(reply[range])
            guard sentence.filter(\.isLetter).count >= Self.lettersToTell else { return true }
            return Self.likelihood(of: source, against: target, in: sentence) < Self.certainty
        }
    }

    private static func likelihood(of language: String, against other: String, in text: String) -> Double {
        let recognizer = NLLanguageRecognizer()
        let wanted = recognized(language)
        recognizer.languageConstraints = wanted + recognized(other)
        recognizer.processString(text)
        return recognizer.languageHypotheses(withMaximum: 4).filter { wanted.contains($0.key) }.values.reduce(0, +)
    }

    /// The recognizer's own names for a language code.
    private static func recognized(_ code: String) -> [NLLanguage] {
        switch Locale.Language(identifier: code).languageCode?.identifier ?? code {
        case "zh": [.simplifiedChinese, .traditionalChinese]
        case "no", "nb": [.norwegian]
        case let base: [NLLanguage(rawValue: base)]
        }
    }

    struct NumbersChanged: Error {}

    /// The whole translation with the numbers that were said. The translator gets many of them wrong in words, so each one it changed is
    /// given again in digits; throws ``NumbersChanged`` when that doesn't help either.
    static func whole(_ text: String, from source: String, to target: String, with translate: Translate) async throws -> String? {
        let said = StatedFacts(in: MarkedSnippets.withoutMarks(text), language: source)
        var sent = text
        for _ in 1...3 {
            guard let reply = try await whole(sent, with: translate) else { return nil }
            let translated = StatedFacts(in: MarkedSnippets.withoutMarks(reply), language: target)
            let numbers = ReplyCheck.numbers(of: said, in: translated)
            if numbers.missing.isEmpty, numbers.madeUp.isEmpty { return reply }
            guard let digits = StatedFacts(in: sent, language: source).writingInDigits(lostIn: translated) else { break }
            try Task.checkCancellation()
            sent = digits
        }
        throw NumbersChanged()
    }

    /// All of `text` in the other language, its line breaks and its marks in place; nil when any of it didn't come back.
    static func whole(_ text: String, with translate: Translate) async throws -> String? {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { Line(String($0)) }
        let sent = lines.indices.filter { MarkedSnippets.holdsLetters(lines[$0].words) }
        guard !sent.isEmpty else { return text }
        let replies = try await translate(sent.map { lines[$0].words })
        guard replies.count == sent.count else { return nil }
        for (index, reply) in zip(sent, replies) {
            guard let reply = usable(reply) else { return nil }
            if MarkedSnippets.areKept(from: lines[index].words, in: reply) {
                lines[index].words = reply
            } else {
                guard let around = try await aroundMarks(lines[index].words, with: translate) else { return nil }
                lines[index].words = around
            }
        }
        return lines.map { $0.lead + $0.words + $0.trail }.joined(separator: "\n")
    }

    /// The words between the marks, each stretch on its own, for a line whose marks came back bent.
    private static func aroundMarks(_ line: String, with translate: Translate) async throws -> String? {
        var pieces = MarkedSnippets.pieces(of: line)
        let sent = pieces.indices.filter { !pieces[$0].isMark && MarkedSnippets.holdsLetters(pieces[$0].text) }
        let stretches = sent.map { Line(pieces[$0].text) }
        let replies = try await translate(stretches.map(\.words))
        guard replies.count == sent.count else { return nil }
        for ((index, stretch), reply) in zip(zip(sent, stretches), replies) {
            guard let reply = usable(reply), MarkedSnippets.areKept(from: "", in: reply) else { return nil }
            pieces[index].text = stretch.lead + reply + stretch.trail
        }
        return pieces.map(\.text).joined()
    }

    private static func usable(_ reply: String?) -> String? {
        guard let trimmed = reply?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// A line's words, and the indent, list sign and spaces around them that no translator sees.
    private struct Line {
        let lead: String
        var words: String
        let trail: String

        init(_ line: String) {
            guard let match = line.wholeMatch(of: /(\s*(?:(?:[-*•–]|[0-9]+[.)]|#{1,6})\s+)?)(.*?)(\s*)/.dotMatchesNewlines()) else {
                (lead, words, trail) = ("", line, "")
                return
            }
            (lead, words, trail) = (String(match.output.1), String(match.output.2), String(match.output.3))
        }
    }
}

/// Why a take meant for another language went in as spoken.
public enum DictationTranslationFailure: Sendable, Equatable, Codable {
    /// This Mac can translate the pair once its languages are downloaded.
    case languagesMissing(source: String, target: String)
    case unsupported(source: String, target: String)
    case timedOut
    /// The translator stopped, or gave back only a part.
    case incomplete
    /// The translation lost, changed or made up a number.
    case numbersNotKept
    /// The model that was asked to translate stopped at its length limit.
    case replyCutOff
    case serviceFailed(service: String?)

    /// What a model's failure to clean up and translate in one go comes to. With no model at all, the languages this Mac lacks are what can be mended.
    init(_ failure: DictationCleanupFailure, pair: DictationTranslationFailure) {
        self = switch failure {
        case .modelUnavailable, .fallbackUnavailable: pair
        case .timedOut: .timedOut
        case .replyCutOff: .replyCutOff
        case .factsNotKept: .numbersNotKept
        case .serviceFailed(let service): .serviceFailed(service: service)
        case .notTranslated(let own): own
        case .modelStopped, .emptyReply, .snippetNotKept, .unknown: .incomplete
        }
    }
}
