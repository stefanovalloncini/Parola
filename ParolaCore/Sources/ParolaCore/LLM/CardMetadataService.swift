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
        var title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let newline = title.firstIndex(of: "\n") { title = String(title[..<newline]) }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”.,;: "))
        return String(title.prefix(80))
    }

    public static func sanitizedSummary(_ raw: String) -> String {
        var summary = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let newline = summary.firstIndex(of: "\n") { summary = String(summary[..<newline]) }
        summary = summary.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“” "))
        return String(summary.prefix(160))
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
        let excerpt = String(text.prefix(excerptCharacters))
        let avoiding = freshWording ? previousTitle : nil
        if let makeModel {
            let model = try await makeModel(textInstructions(prompts, avoiding: avoiding))
            return parse(try await model.respond(to: excerpt))
        }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, visionOS 26.0, *),
           !(await LanguageModelFactory.onDeviceIsMocked()) {
            return try await generateStructured(excerpt: excerpt, prompts: prompts, freshWording: freshWording, avoiding: avoiding)
        }
        #endif
        let model = try await LanguageModelFactory.makeOnDevice(instructions: textInstructions(prompts, avoiding: avoiding))
        return parse(try await model.respond(to: excerpt))
    }

    static func parse(_ reply: String) -> CardMetadata {
        let lines = reply.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let title = CardMetadata.sanitizedTitle(lines.first ?? "")
        let summary = CardMetadata.sanitizedSummary(lines.dropFirst().first ?? "")
        return CardMetadata(title: title, summary: summary)
    }

    static func textInstructions(_ prompts: CardMetadataPrompts, avoiding previousTitle: String? = nil) -> String {
        let title = prompts.title ?? "a title of 3 to 6 words"
        let summary = prompts.summary ?? "one sentence of at most 140 characters saying what the recording is about"
        var instructions = "Reply with exactly two lines in the language of the transcript. Line 1: \(title). Line 2: \(summary). No quotes, no labels, no preamble."
        if let previous = previousTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !previous.isEmpty {
            instructions += " Don't reuse the title \"\(previous)\"; word it differently."
        }
        return instructions
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    private static func generateStructured(
        excerpt: String,
        prompts: CardMetadataPrompts,
        freshWording: Bool,
        avoiding previousTitle: String?
    ) async throws -> CardMetadata {
        try LanguageModelFactory.requireOnDevice()
        let session = LanguageModelSession(instructions: textInstructions(prompts, avoiding: previousTitle))
        // Temperature 1 is the top of the range the SDK documents.
        let options = freshWording ? GenerationOptions(samplingMode: .random(top: 40), temperature: 1) : GenerationOptions()
        let response = try await session.respond(to: excerpt, generating: GenerableCardMetadata.self, options: options)
        return CardMetadata(
            title: CardMetadata.sanitizedTitle(response.content.title),
            summary: CardMetadata.sanitizedSummary(response.content.summary)
        )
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
