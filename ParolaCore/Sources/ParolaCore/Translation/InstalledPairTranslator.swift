import Foundation
import Translation

/// Translates a finished transcript with Apple's on-device translator, over a language pair this
/// Mac already has. It needs no window, so the CLI and the MCP server can run it; a pair that still
/// needs its download is an error here, since only the app can ask for one.
public enum InstalledPairTranslator {
    public static let provider = "apple"
    static let batchSize = 60

    public enum Failure: LocalizedError, Equatable {
        case unknownSourceLanguage
        case notInstalled(source: String, target: String)
        case unsupported(source: String, target: String)
        case needsNewerSystem

        public var errorDescription: String? {
            switch self {
            case .unknownSourceLanguage:
                return "The transcript has no language to translate from. Name the spoken language when you transcribe."
            case .notInstalled(let source, let target):
                return "The \(languageName(source)) → \(languageName(target)) translation languages aren't on this Mac. Download them in System Settings › General › Language & Region › Translation Languages, or translate once in the Parola app."
            case .unsupported(let source, let target):
                return "Apple Translation can't translate \(languageName(source)) into \(languageName(target))."
            case .needsNewerSystem:
                return "Translating needs macOS 26 or later."
            }
        }
    }

    public enum PairStatus: Equatable, Sendable {
        case installed
        case needsDownload
        case unsupported
    }

    /// A target as a caller typed it, trimmed and lowercased; nil when blank.
    public static func target(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Whether a code names a language at all: `it` and `en-US` do, `english` does not.
    public static func isKnownLanguage(_ code: String) -> Bool {
        Locale.LanguageCode(baseCode(code)).isISOLanguage
    }

    /// The language a transcript is in, as a code the translator takes; nil when it never settled on one.
    public static func sourceLanguage(of transcript: Transcript) -> String? {
        SpokenLanguage.realCode(transcript.language)?.lowercased()
    }

    /// Whether two codes name one language: `en-US` and `en` do.
    public static func sameLanguage(_ a: String, _ b: String) -> Bool {
        baseCode(a) == baseCode(b)
    }

    static func baseCode(_ code: String) -> String {
        let lowered = code.lowercased()
        return Locale.Language(identifier: lowered).languageCode?.identifier ?? lowered
    }

    @available(macOS 26.0, iOS 26.0, *)
    public static func status(from source: String, to target: String) async -> PairStatus {
        switch await LanguageAvailability().status(
            from: Locale.Language(identifier: source), to: Locale.Language(identifier: target)
        ) {
        case .installed: return .installed
        case .supported: return .needsDownload
        case .unsupported: return .unsupported
        @unknown default: return .unsupported
        }
    }

    /// A short text in another language, nil when this device lacks the pair or the translator stops.
    public static func text(_ text: String, from source: String, to target: String) async -> String? {
        guard #available(macOS 26.0, iOS 26.0, *), await status(from: source, to: target) == .installed else { return nil }
        let session = TranslationSession(installedSource: Locale.Language(identifier: source), target: Locale.Language(identifier: target))
        return try? await session.translate(text).targetText
    }

    /// The transcript's translation into `target`. A transcript already in that language comes back
    /// with no translation at all.
    @available(macOS 26.0, iOS 26.0, *)
    public static func translate(_ transcript: Transcript, to target: String) async throws -> TranscriptTranslation? {
        guard let source = sourceLanguage(of: transcript) else { throw Failure.unknownSourceLanguage }
        let target = target.lowercased()
        guard !sameLanguage(source, target) else { return nil }
        switch await status(from: source, to: target) {
        case .installed: break
        case .needsDownload: throw Failure.notInstalled(source: source, target: target)
        case .unsupported: throw Failure.unsupported(source: source, target: target)
        }
        let session = TranslationSession(
            installedSource: Locale.Language(identifier: source), target: Locale.Language(identifier: target)
        )
        var translated: [Int: String] = [:]
        let units = lines(of: transcript)
        for start in stride(from: 0, to: units.count, by: batchSize) {
            let batch = units[start..<min(start + batchSize, units.count)]
            let requests = batch.map { TranslationSession.Request(sourceText: $0.text, clientIdentifier: String($0.id)) }
            for response in try await session.translations(from: requests) {
                guard let id = response.clientIdentifier.flatMap(Int.init) else { continue }
                translated[id] = response.targetText
            }
        }
        return TranscriptTranslation(targetLanguage: target, segments: translated, createdAt: Date(), provider: provider)
    }

    /// The segments worth sending, trimmed; a blank one has nothing to translate.
    public static func lines(of transcript: Transcript) -> [(id: Int, text: String)] {
        transcript.segments.compactMap { segment in
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : (id: segment.id, text: text)
        }
    }

    static func languageName(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }
}
