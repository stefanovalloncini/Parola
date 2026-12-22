import Foundation
import SwiftUI
import ParolaCore

enum AppTheme: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .system: return "Automatic"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

@MainActor
@Observable
final class UserSettings {
    @ObservationIgnored private let defaults: UserDefaults

    var modelName: String { didSet { defaults.set(modelName, forKey: "selectedModel") } }
    private var languageRaw: String { didSet { defaults.set(languageRaw, forKey: "selectedLanguageRaw") } }
    var translate: Bool { didSet { defaults.set(translate, forKey: "translate") } }
    var wordTimestamps: Bool { didSet { defaults.set(wordTimestamps, forKey: "wordTimestamps") } }
    var initialPrompt: String { didSet { defaults.set(initialPrompt, forKey: "initialPrompt") } }
    var onboardingComplete: Bool { didSet { defaults.set(onboardingComplete, forKey: "onboardingComplete") } }
    var offerCrashReports: Bool { didSet { defaults.set(offerCrashReports, forKey: "offerCrashReports") } }
    var appearance: AppTheme { didSet { defaults.set(appearance.rawValue, forKey: "appearance") } }
    var generatesCardMetadata: Bool { didSet { defaults.set(generatesCardMetadata, forKey: "generateCardMetadata") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        modelName = defaults.string(forKey: "selectedModel") ?? Self.defaultModelID()
        languageRaw = defaults.string(forKey: "selectedLanguageRaw") ?? ""
        translate = defaults.bool(forKey: "translate")
        wordTimestamps = defaults.object(forKey: "wordTimestamps") == nil ? true : defaults.bool(forKey: "wordTimestamps")
        initialPrompt = defaults.string(forKey: "initialPrompt") ?? ""
        onboardingComplete = defaults.bool(forKey: "onboardingComplete")
        offerCrashReports = defaults.object(forKey: "offerCrashReports") == nil ? true : defaults.bool(forKey: "offerCrashReports")
        appearance = AppTheme(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        generatesCardMetadata = defaults.object(forKey: "generateCardMetadata") == nil ? true : defaults.bool(forKey: "generateCardMetadata")
    }

    /// Core's default, as long as it can run a live take: iOS records only through the streaming session.
    static func defaultModelID(
        configuration: ManagedConfiguration = .shared,
        isInstalled: (String) -> Bool = { ModelStore.shared.isInstalled($0) }
    ) -> String {
        let id = ModelCatalog.defaultModelID(
            for: TranscriptionOptions(), configuration: configuration, isInstalled: isInstalled
        )
        return ModelCatalog.canStream(id: id, for: .take) ? id : ModelCatalog.fallbackModelID
    }

    /// The model a recording runs on: the picked one, or, when that can't record, a Whisper model already on the phone, else the default.
    func takeModel(
        configuration: ManagedConfiguration = .shared,
        isInstalled: (String) -> Bool = { ModelStore.shared.isInstalled($0) }
    ) -> String {
        guard !ModelCatalog.canStream(id: modelName, for: .take) else { return modelName }
        let installed = configuration.filterAllowed(ModelCatalog.all).filter {
            ModelCatalog.canStream(id: $0.id, for: .take) && isInstalled($0.id)
                && ModelCatalog.staticCapabilities(for: $0)?.supportedLanguages.allows(language) == true
        }
        return (installed.first { $0.category == .recommended } ?? installed.first)?.id
            ?? Self.defaultModelID(configuration: configuration, isInstalled: isInstalled)
    }

    /// Midway between a 6 GB phone (about 5.7 GiB reported) and an 8 GB one (about 7.45 GiB).
    static let smallPhoneMemoryBytes: UInt64 = 13 << 29
    static let smallPhoneModelID = "openai_whisper-small"

    var hasStoredModelPick: Bool { defaults.object(forKey: "selectedModel") != nil }

    /// Preselects Whisper Small on a small phone, only while nothing is stored and no managed default applies.
    func preselectFirstRunModel(
        configuration: ManagedConfiguration = .shared,
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) {
        guard !hasStoredModelPick, configuration.defaultModel == nil,
              physicalMemory < Self.smallPhoneMemoryBytes else { return }
        modelName = Self.smallPhoneModelID
    }

    func confirmModelChoice() {
        defaults.set(modelName, forKey: "selectedModel")
    }

    var language: String? {
        get { languageRaw.isEmpty ? nil : languageRaw }
        set { languageRaw = newValue ?? "" }
    }

    /// What a run is asked for: English while the model knows no other language, whatever `language` says.
    var runLanguage: String? {
        ModelCatalog.staticCapabilities(forID: modelName)?.supportedLanguages.isEnglishOnly == true ? "en" : language
    }
}
