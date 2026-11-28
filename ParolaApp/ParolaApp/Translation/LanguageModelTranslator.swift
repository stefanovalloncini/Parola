import Foundation
import ParolaCore

/// Sends numbered lines to the AI service picked for translation; a line the model drops or merges stays untranslated.
struct LanguageModelTranslator: TranscriptTranslating {
    static let instructions = "You translate transcripts. Keep each line's number and tab, translate only the text after them, and reply with nothing else."
    static let batchSize = 20

    let model: any LanguageModel
    let providerName: String

    func translate(
        _ texts: [(id: Int, text: String)], from source: String?, to target: String
    ) async throws -> [Int: String] {
        let reply = try await model.respond(to: Self.prompt(for: texts, from: source, to: target))
        return Self.parse(reply, expecting: Set(texts.map(\.id)))
    }

    static func prompt(for texts: [(id: Int, text: String)], from source: String?, to target: String) -> String {
        let into = SupportedLanguages.englishName(for: target)
        let header = source.map { "Translate these lines from \(SupportedLanguages.englishName(for: $0)) into \(into)." }
            ?? "Translate these lines into \(into)."
        let lines = texts.map { "\($0.id)\t\($0.text.replacingOccurrences(of: "\n", with: " "))" }
        return ([header, ""] + lines).joined(separator: "\n")
    }

    static func parse(_ reply: String, expecting ids: Set<Int>) -> [Int: String] {
        var out: [Int: String] = [:]
        for line in reply.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let digits = trimmed.prefix { $0.isNumber }
            guard let id = Int(digits), ids.contains(id) else { continue }
            let rest = trimmed.dropFirst(digits.count).drop { $0 == "\t" || $0 == " " || $0 == "." || $0 == ":" || $0 == ")" }
            let text = rest.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { out[id] = text }
        }
        return out
    }
}
