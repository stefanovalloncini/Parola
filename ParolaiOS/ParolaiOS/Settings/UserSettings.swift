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

    init(defaults: UserDefaults = .standard, memory: UInt64? = ModelCatalog.deviceMemory) {
        self.defaults = defaults
        // Settings restored from another phone's backup can name a model this one has no memory for.
        let stored = defaults.string(forKey: "selectedModel").flatMap { id in
            ModelCatalog.isListed(id, installed: ModelStore.shared.isInstalled(id), memory: memory) ? id : nil
        }
        modelName = stored ?? Self.defaultModelID(memory: memory)
        languageRaw = defaults.string(forKey: "selectedLanguageRaw") ?? ""
        translate = defaults.bool(forKey: "translate")
        wordTimestamps = defaults.object(forKey: "wordTimestamps") == nil ? true : defaults.bool(forKey: "wordTimestamps")
        initialPrompt = defaults.string(forKey: "initialPrompt") ?? ""
        onboardingComplete = defaults.bool(forKey: "onboardingComplete")
        offerCrashReports = defaults.object(forKey: "offerCrashReports") == nil ? true : defaults.bool(forKey: "offerCrashReports")
        appearance = AppTheme(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        generatesCardMetadata = defaults.object(forKey: "generateCardMetadata") == nil ? true : defaults.bool(forKey: "generateCardMetadata")
    }

    /// Core's default, as long as it can run a live take: iOS records only through the streaming session. Whisper Small instead of the smallest one, which gets far more words wrong.
    static func defaultModelID(
        configuration: ManagedConfiguration = .shared,
        memory: UInt64? = ModelCatalog.deviceMemory,
        isInstalled: (String) -> Bool = { ModelStore.shared.isInstalled($0) }
    ) -> String {
        let id = ModelCatalog.defaultModelID(
            for: TranscriptionOptions(), configuration: configuration, isInstalled: isInstalled
        )
        if ModelCatalog.canStream(id: id, for: .take), id != ModelCatalog.fallbackModelID || configuration.defaultModel == id,
           ModelCatalog.isListed(id, installed: isInstalled(id), memory: memory, configuration: configuration) { return id }
        return configuration.filterAllowed(ModelCatalog.all).contains { $0.id == firstModelID } ? firstModelID : ModelCatalog.fallbackModelID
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

    /// What a first start chooses, on every phone.
    nonisolated static let firstModelID = "openai_whisper-small"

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
