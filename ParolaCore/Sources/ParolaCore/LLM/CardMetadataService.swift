import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

public struct CardMetadata: Sendable, Equatable {
    public var title: String
    public var summary: String

    public init(title: String, summary: String) {
        self.title = title
        self.summary = summary
    }

    public static func sanitizedTitle(_ raw: String) -> String {
        guard let line = firstPlainLine(of: raw) else { return "" }
        let edges = CharacterSet(charactersIn: "\"'“”«».,;: ")
        let title = withoutMarkup(line.trimmingCharacters(in: edges)).trimmingCharacters(in: edges)
        return String(title.prefix(80))
    }

    public static func sanitizedSummary(_ raw: String) -> String {
        guard let line = firstPlainLine(of: raw) else { return "" }
        let edges = CharacterSet(charactersIn: "\"'“”«» ")
        let summary = withoutMarkup(line.trimmingCharacters(in: edges)).trimmingCharacters(in: edges)
        return String(summary.prefix(160))
    }

    /// A line without the Markdown and the label or number a model puts before its answer: "## ", "**…**", "Title:", "Line 1:", "1. ".
    static func withoutMarkup(_ line: String) -> String {
        let patterns: [(String, String)] = [
            (#"^#{1,6}\s+"#, ""),
            (#"\*\*(.+?)\*\*"#, "$1"),
            (#"^__(.+)__$"#, "$1"),
            (#"^\*([^*].*)\*$"#, "$1"),
            (#"^\d+[.)]\s+"#, ""),
            (#"^(?i:line\s*\d+|title|titolo|summary|riassunto|sommario)\s*:\s*"#, ""),
        ]
        return patterns.reduce(line) { text, pattern in
            text.replacingOccurrences(of: pattern.0, with: pattern.1, options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
    }

    /// Whether a field reads as the model apologising instead of answering.
    static func looksLikeRefusal(_ text: String) -> Bool {
        let opening = text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”«» "))
        return refusalOpenings.contains { opening.hasPrefix($0) }
    }

    private static let refusalOpenings = [
        "i'm sorry", "i am sorry", "i apologize", "i can't", "i cannot", "i'm unable", "i am unable", "i won't", "as an ai",
        "mi dispiace", "spiacente", "non posso", "non sono in grado",
    ]

    /// The non-empty lines of `raw` once code fences, braces and backticks are gone.
    static func plainLines(_ raw: String) -> [String] {
        let withoutFences = raw.replacingOccurrences(of: "```[A-Za-z]*", with: "", options: .regularExpression)
        let withoutMarks = String(withoutFences.unicodeScalars.filter { !"{}`".unicodeScalars.contains($0) })
        return withoutMarks
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ":,; \t")) }
            .filter { !$0.isEmpty }
    }

    private static func firstPlainLine(of raw: String) -> String? {
        guard let line = plainLines(raw).first, line.range(of: #"^"[^"]*"\s*:"#, options: .regularExpression) == nil else { return nil }
        return line
    }
}

public struct CardMetadataPrompts: Sendable, Equatable {
    public var title: String?
    public var summary: String?

    public init(title: String? = nil, summary: String? = nil) {
        self.title = title
        self.summary = summary
    }
}

public enum CardMetadataService {
    public enum Failure: Error, Equatable {
        case tooShort
        case featureDisabled
    }

    public static let minimumCharacters = 40
    static let excerptCharacters = 3000
    static let excerptWindows = 4
    static let excerptGap = "\n…\n"

    /// `freshWording` is for someone who asked again: the on-device model samples more freely than a plain run does,
    /// and `previousTitle` is the one to steer away from. `makeModel` is the model picked for the task when it isn't
    /// the on-device one; it gets the instructions and answers as two lines of text.
    public static func generate(
        for transcript: Transcript,
        prompts: CardMetadataPrompts = .init(),
        features: FeatureSet = .resolve(),
        freshWording: Bool = false,
        previousTitle: String? = nil,
        makeModel: (@Sendable (String?) async throws -> any LanguageModel)? = nil
    ) async throws -> CardMetadata {
        guard features.isEnabled(.ai) else { throw Failure.featureDisabled }
        let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= minimumCharacters else { throw Failure.tooShort }
        let excerpt = Self.excerpt(of: text)
        let avoiding = freshWording ? previousTitle : nil
        let language = writtenLanguage(of: excerpt, heard: transcript.language)
        if let makeModel {
            let model = try await makeModel(textInstructions(prompts, language: language, avoiding: avoiding))
            return parse(try await model.respond(to: excerpt))
        }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, visionOS 26.0, *),
           !(await LanguageModelFactory.onDeviceIsMocked()) {
            return try await answer(
                structured: { try await generateStructured(excerpt: excerpt, prompts: prompts, language: language, freshWording: freshWording, avoiding: avoiding) },
                asJSON: { try await respondAsJSON(excerpt: excerpt, prompts: prompts, language: language, freshWording: freshWording, avoiding: avoiding) }
            )
        }
        #endif
        let model = try await LanguageModelFactory.makeOnDevice(instructions: textInstructions(prompts, language: language, avoiding: avoiding))
        return parse(try await model.respond(to: excerpt))
    }

    /// The on-device model refuses a structured card for some talks about attacks, yet writes it as JSON; that counts only if it parses and doesn't apologise.
    static func answer(
        structured: @Sendable () async throws -> CardMetadata,
        asJSON: @Sendable () async throws -> String
    ) async throws -> CardMetadata {
        do {
            return try await structured()
        } catch where LanguageModelFactory.isDeclined(error) {
            try Task.checkCancellation()
            ParolaLog.notice(.ai, "card metadata declined as a structured answer, asking for JSON", [.error: .error(error)])
            guard let card = jsonCard(in: try await asJSON()) else { throw error }
            return card
        }
    }

    static func jsonCard(in reply: String) -> CardMetadata? {
        guard let fields = jsonFields(in: reply), let title = fields["title"], let summary = fields["summary"],
              !CardMetadata.looksLikeRefusal(title), !CardMetadata.looksLikeRefusal(summary)
        else { return nil }
        let card = CardMetadata(title: CardMetadata.sanitizedTitle(title), summary: CardMetadata.sanitizedSummary(summary))
        return card.title.isEmpty || card.summary.isEmpty ? nil : card
    }

    /// The opening of a transcript up to twice the budget, as before; of a longer one, `excerptWindows` stretches from its opening to its close.
    static func excerpt(of text: String, budget: Int = excerptCharacters, windows: Int = excerptWindows) -> String {
        guard text.count > budget * 2, windows > 1 else { return String(text.prefix(budget)) }
        let characters = Array(text)
        let width = (budget - excerptGap.count * (windows - 1)) / windows
        let lastStart = characters.count - width
        return (0..<windows).map { index in
            let start = lastStart * index / (windows - 1)
            return wholeWords(characters, from: start, to: start + width)
        }
        .joined(separator: excerptGap)
    }

    private static func wholeWords(_ characters: [Character], from start: Int, to end: Int) -> String {
        let lower = ScriptSpacing.firstCut(in: characters, from: start, before: end) ?? start
        let upper = ScriptSpacing.lastCut(in: characters, from: end, after: lower) ?? end
        return String(characters[lower..<upper]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parse(_ reply: String) -> CardMetadata {
        if let fields = jsonFields(in: reply) {
            return CardMetadata(
                title: CardMetadata.sanitizedTitle(fields["title"] ?? ""),
                summary: CardMetadata.sanitizedSummary(fields["summary"] ?? "")
            )
        }
        let lines = CardMetadata.plainLines(withoutLeadIns(reply))
        return CardMetadata(
            title: CardMetadata.sanitizedTitle(lines.first ?? ""),
            summary: CardMetadata.sanitizedSummary(lines.dropFirst().first ?? "")
        )
    }

    /// Drops lines like "Here's a title:" or "**Summary:**" that only announce what follows.
    private static func withoutLeadIns(_ reply: String) -> String {
        reply.split(whereSeparator: \.isNewline)
            .filter { !$0.trimmingCharacters(in: CharacterSet(charactersIn: "*_ \t")).hasSuffix(":") }
            .joined(separator: "\n")
    }

    private static func jsonFields(in reply: String) -> [String: String]? {
        guard let open = reply.firstIndex(of: "{"), let close = reply.lastIndex(of: "}"), open < close,
              let object = try? JSONSerialization.jsonObject(with: Data(reply[open...close].utf8)) as? [String: Any]
        else { return nil }
        return object.reduce(into: [:]) { fields, pair in
            if let text = pair.value as? String { fields[pair.key.lowercased()] = text }
        }
    }

    /// The language to name in the instructions: the one the words are in, when the transcript says the same.
    static func writtenLanguage(of text: String, heard language: String) -> String? {
        guard let code = TextLanguageGuess.dominantLanguage(of: text), language.lowercased().hasPrefix(code) else { return nil }
        return code
    }

    private static func languageSentence(_ code: String?) -> String {
        code.map { " Write both in \(TranscriptLanguageName.english($0))." } ?? ""
    }

    static func textInstructions(_ prompts: CardMetadataPrompts, language: String? = nil, avoiding previousTitle: String? = nil) -> String {
        let instructions = "Reply with exactly two lines in the language of the transcript. Line 1: \(titleAsk(prompts)). Line 2: \(summaryAsk(prompts)). No quotes, no labels, no preamble."
        return instructions + languageSentence(language) + avoidingSentence(previousTitle)
    }

    static func jsonInstructions(_ prompts: CardMetadataPrompts, language: String? = nil, avoiding previousTitle: String? = nil) -> String {
        let instructions = #"Reply with only a JSON object with two string keys, in the language of the transcript: "title", \#(titleAsk(prompts)); "summary", \#(summaryAsk(prompts)). No other text."#
        return instructions + languageSentence(language) + avoidingSentence(previousTitle)
    }

    private static func titleAsk(_ prompts: CardMetadataPrompts) -> String {
        prompts.title ?? "a title of 3 to 6 words"
    }

    private static func summaryAsk(_ prompts: CardMetadataPrompts) -> String {
        prompts.summary ?? "one sentence of at most 140 characters saying what the recording is about"
    }

    private static func avoidingSentence(_ previousTitle: String?) -> String {
        guard let previous = previousTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !previous.isEmpty else { return "" }
        return " Don't reuse the title \"\(previous)\"; word it differently."
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    private static func generateStructured(
        excerpt: String,
        prompts: CardMetadataPrompts,
        language: String?,
        freshWording: Bool,
        avoiding previousTitle: String?
    ) async throws -> CardMetadata {
        try LanguageModelFactory.requireOnDevice()
        let session = LanguageModelSession(instructions: textInstructions(prompts, language: language, avoiding: previousTitle))
        let response = try await session.respond(to: excerpt, generating: GenerableCardMetadata.self, options: options(freshWording: freshWording))
        return CardMetadata(
            title: CardMetadata.sanitizedTitle(response.content.title),
            summary: CardMetadata.sanitizedSummary(response.content.summary)
        )
    }

    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    private static func respondAsJSON(
        excerpt: String,
        prompts: CardMetadataPrompts,
        language: String?,
        freshWording: Bool,
        avoiding previousTitle: String?
    ) async throws -> String {
        let session = LanguageModelSession(instructions: jsonInstructions(prompts, language: language, avoiding: previousTitle))
        return try await session.respond(to: excerpt, options: options(freshWording: freshWording)).content
    }

    /// Tokens a title and its line of summary never reach; an answer that does has lost its way.
    private static let longestAnswer = 600

    /// Temperature 1 is the top of the range the SDK documents.
    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    static func options(freshWording: Bool) -> GenerationOptions {
        freshWording
            ? GenerationOptions(samplingMode: .random(top: 40), temperature: 1, maximumResponseTokens: longestAnswer)
            : GenerationOptions(maximumResponseTokens: longestAnswer)
    }
    #endif
}

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@Generable
struct GenerableCardMetadata: Sendable {
    @Guide(description: "Three to six words, in the language of the transcript, no quotes.")
    var title: String

    @Guide(description: "One sentence of at most 140 characters saying what the recording is about, in the language of the transcript.")
    var summary: String
}
#endif
