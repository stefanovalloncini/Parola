import Foundation

/// Reads MDM-pushed configuration from the standard `com.apple.configuration.managed` UserDefaults domain.
/// `@unchecked Sendable` is safe because this only reads from `UserDefaults`, which is thread-safe on Darwin.
public struct ManagedConfiguration: @unchecked Sendable {
    public enum Key: String, Sendable, CaseIterable {
        case defaultModel
        case allowedEngines
        case enabledFeatures
        case disableYouTubeIngestion
        case disableDictation
        case disableDictationHistory
        case disableDestinations
        case disableCloudLLM
        case disableModelDownloads
        case requireEnglishOnly
        case aiServices
        case disableCloudTranscription
        case hidePersonalData
        case hidePersonalDataFromOnlineAI
    }

    private let storage: UserDefaults
    private let domainKey: String
    private let dictOverride: [String: Any]?

    public init(
        storage: UserDefaults = .standard,
        domainKey: String = "com.apple.configuration.managed"
    ) {
        self.storage = storage
        self.domainKey = domainKey
        self.dictOverride = nil
    }

    /// Backs the configuration with a fixed dict instead of defaults, for the debug-only plist seam.
    public init(plistOverride: [String: Any]) {
        self.storage = .standard
        self.domainKey = "com.apple.configuration.managed"
        self.dictOverride = plistOverride
    }

    public static let shared = ManagedConfiguration()

    private var managedDict: [String: Any]? {
        dictOverride ?? storage.dictionary(forKey: domainKey)
    }

    public var defaultModel: String? {
        managedDict?[Key.defaultModel.rawValue] as? String
    }

    public var allowedEngines: [EngineID]? {
        guard let raw = managedDict?[Key.allowedEngines.rawValue] as? [String] else {
            return nil
        }
        return raw.map { EngineID($0) }
    }

    /// Feature allowlist for deployments; absent means every feature is enabled.
    public var enabledFeatures: [String]? {
        managedDict?[Key.enabledFeatures.rawValue] as? [String]
    }

    public var disableYouTubeIngestion: Bool {
        managedDict?[Key.disableYouTubeIngestion.rawValue] as? Bool ?? false
    }

    public var disableDictation: Bool {
        managedDict?[Key.disableDictation.rawValue] as? Bool ?? false
    }

    public var disableDictationHistory: Bool {
        managedDict?[Key.disableDictationHistory.rawValue] as? Bool ?? false
    }

    /// Hides the Send To pane, its menus and the auto-send hook.
    public var disableDestinations: Bool {
        managedDict?[Key.disableDestinations.rawValue] as? Bool ?? false
    }

    public static let userPrivacyModeKey = "parola.userPrivacyMode"

    /// Override for the store holding the user's own privacy-mode toggle. The app points
    /// this at its suite-aware defaults at bootstrap so `shared` (built on .standard for
    /// the MDM dict) sees the toggle the Settings pane writes. Set once before any reader;
    /// UserDefaults is thread-safe on Darwin.
    nonisolated(unsafe) public static var userSettingsStore: UserDefaults?

    public var disableCloudLLM: Bool {
        policyDisablesCloudLLM || (Self.userSettingsStore ?? storage).bool(forKey: Self.userPrivacyModeKey)
    }

    /// The administrator's half of `disableCloudLLM`, without the user's own switch.
    public var policyDisablesCloudLLM: Bool {
        managedDict?[Key.disableCloudLLM.rawValue] as? Bool == true
    }

    public var disableModelDownloads: Bool {
        managedDict?[Key.disableModelDownloads.rawValue] as? Bool ?? false
    }

    public var requireEnglishOnly: Bool {
        managedDict?[Key.requireEnglishOnly.rawValue] as? Bool ?? false
    }

    /// AI services set up for every user, in the order given; an entry that isn't a dictionary or names no kind is skipped.
    public var aiServices: [ManagedAIService] {
        let entries = managedDict?[Key.aiServices.rawValue] as? [Any] ?? []
        return entries.compactMap { ($0 as? [String: Any]).flatMap(ManagedAIService.init(entry:)) }
    }

    /// Keeps every file's audio on this Mac: no online service is offered for transcription.
    public var disableCloudTranscription: Bool {
        managedDict?[Key.disableCloudTranscription.rawValue] as? Bool ?? false
    }

    /// Hides every kind of personal data in what leaves the app as text, whatever the person's own switch says.
    public var hidePersonalData: Bool {
        managedDict?[Key.hidePersonalData.rawValue] as? Bool ?? false
    }

    /// Hides it in what goes to an online AI service.
    public var hidePersonalDataFromOnlineAI: Bool {
        managedDict?[Key.hidePersonalDataFromOnlineAI.rawValue] as? Bool ?? false
    }

    /// The administrator's word on sending audio out: this switch, the one for cloud AI, or an engine allowlist that
    /// leaves the online engine out.
    public var policyForbidsCloudTranscription: Bool {
        disableCloudTranscription || policyDisablesCloudLLM || allowedEngines.map { !$0.contains(.cloud) } ?? false
    }

    /// True if any managed policy is active. Useful for showing a "Managed device" banner.
    public var isActive: Bool {
        guard let dict = managedDict else { return false }
        return !dict.isEmpty
    }

    /// Returns whether the given key is currently being enforced (i.e. has a value in the managed dict).
    public func isManaged(_ key: Key) -> Bool {
        managedDict?[key.rawValue] != nil
    }

    /// Filters a list of model variants by the managed engine allowlist. No-op if no allowlist set.
    public func filterAllowed(_ variants: [ModelVariant]) -> [ModelVariant] {
        guard let allowed = allowedEngines else { return variants }
        let allowedSet = Set(allowed)
        return variants.filter { allowedSet.contains($0.engineID) }
    }
}

/// One AI service an administrator sets up for every user. The configuration never carries a key: each person adds
/// theirs in Settings, where it is kept in the Keychain.
public struct ManagedAIService: Sendable, Hashable {
    /// The service as the app's settings name it: openAI, anthropic, groq, cerebras, ollama or custom.
    public let kind: String
    public let name: String?
    public let endpoint: URL?
    public let model: String?
    /// The model a custom server transcribes files with; without one the service only answers AI tasks.
    public let transcriptionModel: String?
    /// The largest part a custom server is sent, in megabytes; 0 is no limit, nil the app's default.
    public let largestUploadMB: Int?

    public init(
        kind: String, name: String? = nil, endpoint: URL? = nil, model: String? = nil,
        transcriptionModel: String? = nil, largestUploadMB: Int? = nil
    ) {
        self.kind = kind
        self.name = name
        self.endpoint = endpoint
        self.model = model
        self.transcriptionModel = transcriptionModel
        self.largestUploadMB = largestUploadMB
    }

    private static let largestUploadMBRange = 0...1_000_000

    /// A blank field reads as absent, and so does an endpoint that isn't a web address or a size that isn't whole megabytes.
    init?(entry: [String: Any]) {
        guard let kind = Self.text(entry["kind"]) else { return nil }
        let endpoint = Self.text(entry["endpoint"]).flatMap(URL.init(string:)).flatMap { url in
            ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host != nil ? url : nil
        }
        self.init(
            kind: kind, name: Self.text(entry["name"]), endpoint: endpoint, model: Self.text(entry["model"]),
            transcriptionModel: Self.text(entry["transcriptionModel"]), largestUploadMB: Self.megabytes(entry["largestUploadMB"])
        )
    }

    private static func text(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// A number, or text of digits as `defaults write` stores one; a boolean or a fraction is not a size.
    private static func megabytes(_ value: Any?) -> Int? {
        guard let value, CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID() else { return nil }
        let number = value as? Int ?? text(value).flatMap { Int($0) }
        return number.flatMap { largestUploadMBRange.contains($0) ? $0 : nil }
    }
}
