import AppIntents
import Foundation

/// A transcription model, as the Transcribe File action offers it: the ones on this Mac, by name.
public struct TranscriptionModelEntity: AppEntity {
    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Model")
    public static let defaultQuery = TranscriptionModelQuery()

    public let id: String

    public init(id: String) {
        self.id = id
    }

    public var name: String { ModelCatalog.variant(id: id)?.displayName ?? id }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

public struct TranscriptionModelQuery: EntityQuery {
    public init() {}

    /// Any model a Shortcut names resolves, so one this Mac doesn't hold can be reported by name when the action runs.
    public func entities(for identifiers: [String]) async throws -> [TranscriptionModelEntity] {
        identifiers.map(TranscriptionModelEntity.init(id:))
    }

    public func suggestedEntities() async throws -> [TranscriptionModelEntity] {
        let installed = await MainActor.run { IntentPerformers.installedModels?() }
        let ids = installed ?? ((try? ModelStore.shared.installedModels()) ?? []).map(\.name)
        return ids.map(TranscriptionModelEntity.init(id:))
    }
}

/// A spoken language for the Transcribe File action, or Auto-detect.
public struct TranscriptionLanguageEntity: AppEntity {
    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Language")
    public static let defaultQuery = TranscriptionLanguageQuery()
    public static let automaticID = "auto"

    public let id: String

    public init(id: String) {
        self.id = id
    }

    var name: String {
        Locale.current.localizedString(forLanguageCode: id)?.capitalized(with: .current) ?? WhisperLanguages.englishName(for: id) ?? id
    }

    public var displayRepresentation: DisplayRepresentation {
        id == Self.automaticID ? DisplayRepresentation(title: "Auto-detect") : DisplayRepresentation(title: "\(name)")
    }
}

public struct TranscriptionLanguageQuery: EntityStringQuery {
    public init() {}

    public func entities(for identifiers: [String]) async throws -> [TranscriptionLanguageEntity] {
        identifiers
            .filter { $0 == TranscriptionLanguageEntity.automaticID || WhisperLanguages.codes.contains($0) }
            .map(TranscriptionLanguageEntity.init(id:))
    }

    public func entities(matching string: String) async throws -> [TranscriptionLanguageEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return try await suggestedEntities() }
        return Self.languages.filter { $0.name.localizedStandardContains(query) || $0.id.caseInsensitiveCompare(query) == .orderedSame }
    }

    public func suggestedEntities() async throws -> [TranscriptionLanguageEntity] {
        [TranscriptionLanguageEntity(id: TranscriptionLanguageEntity.automaticID)] + Self.languages
    }

    private static var languages: [TranscriptionLanguageEntity] {
        WhisperLanguages.codes.map(TranscriptionLanguageEntity.init(id:))
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

public enum SpeakerDetectionChoice: String, AppEnum {
    case on
    case off

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Speaker Detection")
    public static let caseDisplayRepresentations: [SpeakerDetectionChoice: DisplayRepresentation] = [
        .on: "Detect Speakers",
        .off: "Don't Detect Speakers",
    ]
}

public enum TranscribeFileResultChoice: String, AppEnum {
    case textOnly
    case saveToLibrary

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Result")
    public static let caseDisplayRepresentations: [TranscribeFileResultChoice: DisplayRepresentation] = [
        .textOnly: "Return the Text Only",
        .saveToLibrary: "Also Save to Library",
    ]
}

/// What a Transcribe File action asked for; every choice it leaves empty follows the app's own setting.
public struct TranscribeFileRequest: Sendable, Equatable {
    public enum Language: Sendable, Equatable {
        case automatic
        case code(String)
    }

    /// The model, language and speaker detection one run uses.
    public struct Settings: Sendable, Equatable {
        public var model: String
        /// nil detects the language.
        public var language: String?
        public var detectsSpeakers: Bool

        public init(model: String, language: String?, detectsSpeakers: Bool) {
            self.model = model
            self.language = language
            self.detectsSpeakers = detectsSpeakers
        }
    }

    public var model: String?
    public var language: Language?
    public var detectsSpeakers: Bool?
    public var savesToLibrary: Bool

    public static let appDefaults = TranscribeFileRequest(model: nil, language: nil, detectsSpeakers: nil, savesToLibrary: true)

    public init(model: String?, language: Language?, detectsSpeakers: Bool?, savesToLibrary: Bool) {
        self.model = model
        self.language = language
        self.detectsSpeakers = detectsSpeakers
        self.savesToLibrary = savesToLibrary
    }

    public init(
        model: TranscriptionModelEntity?, language: TranscriptionLanguageEntity?,
        speakers: SpeakerDetectionChoice?, result: TranscribeFileResultChoice
    ) {
        self.init(
            model: model?.id,
            language: language.map { $0.id == TranscriptionLanguageEntity.automaticID ? .automatic : .code($0.id) },
            detectsSpeakers: speakers.map { $0 == .on },
            savesToLibrary: result == .saveToLibrary
        )
    }

    /// True when the action picked a model itself, which then has to be on this Mac already.
    public var namesModel: Bool { model != nil }

    public func applied(to settings: Settings) -> Settings {
        let language: String? = switch self.language {
        case nil: settings.language
        case .automatic: nil
        case .code(let code): code
        }
        return Settings(model: model ?? settings.model, language: language, detectsSpeakers: detectsSpeakers ?? settings.detectsSpeakers)
    }
}
