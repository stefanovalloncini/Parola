import Foundation
import Testing
@testable import Parola
import ParolaCore

@Suite("UserSettings language mapping")
@MainActor
struct UserSettingsTests {
    private func freshDefaults() -> UserDefaults {
        temporaryDefaults()
    }

    @Test("a managed default model is the first-launch pick")
    func managedDefaultModel() {
        let managed = ManagedConfiguration(plistOverride: ["defaultModel": "openai_whisper-base"])
        #expect(UserSettings.defaultModelID(configuration: managed, isInstalled: { _ in false }) == "openai_whisper-base")
    }

    @Test("an installed recommended Whisper is the default")
    func installedRecommendedIsTheDefault() {
        let turbo = "openai_whisper-large-v3_turbo"
        let id = UserSettings.defaultModelID(
            configuration: ManagedConfiguration(plistOverride: [:]), isInstalled: { $0 == turbo }
        )
        #expect(id == turbo)
    }

    @Test("a small phone is preselected Whisper Small on first run, a big one is left alone")
    func firstRunMemoryRule() {
        let config = ManagedConfiguration(plistOverride: [:])
        let small = UserSettings(defaults: freshDefaults())
        small.preselectFirstRunModel(configuration: config, memory: UInt64(5.7 * Double(1 << 30)))
        let big = UserSettings(defaults: freshDefaults())
        let before = big.modelName
        big.preselectFirstRunModel(configuration: config, memory: UInt64(7.45 * Double(1 << 30)))
        #expect(small.modelName == UserSettings.smallPhoneModelID)
        #expect(ModelCatalog.canStream(id: small.modelName, for: .take))
        #expect(big.modelName == before)
    }

    @Test("a stored pick is never changed by the memory rule")
    func pickedModelStays() {
        let defaults = freshDefaults()
        defaults.set("openai_whisper-large-v3_turbo", forKey: "selectedModel")
        let settings = UserSettings(defaults: defaults)
        settings.preselectFirstRunModel(
            configuration: ManagedConfiguration(plistOverride: [:]), memory: 4 << 30
        )
        #expect(settings.modelName == "openai_whisper-large-v3_turbo")
    }

    @Test("settings from another phone's backup don't bring a model this one can't hold")
    func restoredModelFits() {
        let turbo = "openai_whisper-large-v3_turbo"
        let defaults = freshDefaults()
        defaults.set(turbo, forKey: "selectedModel")
        #expect(UserSettings(defaults: defaults, memory: UInt64(5.7 * Double(1 << 30))).modelName == UserSettings.smallPhoneModelID)
        #expect(UserSettings(defaults: defaults, memory: UInt64(7.45 * Double(1 << 30))).modelName == turbo)
    }

    @Test("confirming the onboarding choice stores it")
    func confirmStoresThePick() {
        let defaults = freshDefaults()
        let settings = UserSettings(defaults: defaults)
        settings.preselectFirstRunModel(
            configuration: ManagedConfiguration(plistOverride: [:]), memory: 4 << 30
        )
        settings.confirmModelChoice()
        #expect(UserSettings(defaults: defaults).modelName == UserSettings.smallPhoneModelID)
    }

    @Test("a default that cannot run a live take gives way to the smallest Whisper")
    func nonStreamingDefaultFallsBack() {
        let id = UserSettings.defaultModelID(
            configuration: ManagedConfiguration(plistOverride: [:]), isInstalled: { _ in false }
        )
        #expect(ModelCatalog.canStream(id: id, for: .take))
        #expect(id == ModelCatalog.fallbackModelID)
    }

    @Test("a recording runs on an installed Whisper when the picked model can't record")
    func recordingModel() {
        let config = ManagedConfiguration(plistOverride: [:])
        let settings = UserSettings(defaults: freshDefaults())
        settings.modelName = "apple-speech-analyzer"
        #expect(settings.takeModel(configuration: config, isInstalled: { $0 == "openai_whisper-base" }) == "openai_whisper-base")
        #expect(settings.takeModel(configuration: config, isInstalled: { _ in false }) == ModelCatalog.fallbackModelID)
        settings.modelName = "openai_whisper-small"
        #expect(settings.takeModel(configuration: config, isInstalled: { _ in false }) == "openai_whisper-small")
    }

    @Test("language defaults to nil when nothing is stored")
    func defaultsToNil() {
        let settings = UserSettings(defaults: freshDefaults())
        #expect(settings.language == nil)
    }

    @Test("setting a code exposes it through language")
    func setsCode() {
        let settings = UserSettings(defaults: freshDefaults())
        settings.language = "it"
        #expect(settings.language == "it")
    }

    @Test("setting language to nil clears the stored value")
    func clearsOnNil() {
        let settings = UserSettings(defaults: freshDefaults())
        settings.language = "de"
        settings.language = nil
        #expect(settings.language == nil)
    }

    @Test("an empty stored string reads back as nil")
    func emptyStringIsNil() {
        let defaults = freshDefaults()
        defaults.set("", forKey: "selectedLanguageRaw")
        let settings = UserSettings(defaults: defaults)
        #expect(settings.language == nil)
    }

    @Test("a stored code is read back on init")
    func readsStoredCode() {
        let defaults = freshDefaults()
        defaults.set("fr", forKey: "selectedLanguageRaw")
        let settings = UserSettings(defaults: defaults)
        #expect(settings.language == "fr")
    }

    @Test("an English-only model runs in English and leaves the language picked before")
    func englishOnlyKeepsThePick() {
        let defaults = freshDefaults()
        let settings = UserSettings(defaults: defaults)
        settings.language = "it"
        settings.modelName = "openai_whisper-tiny.en"
        #expect(settings.runLanguage == "en")
        settings.modelName = "openai_whisper-tiny"
        #expect(settings.runLanguage == "it")
        #expect(UserSettings(defaults: defaults).language == "it")
    }

    @Test("a programmatic write notifies observers")
    func writeIsObservable() async {
        let settings = UserSettings(defaults: freshDefaults())
        await confirmation("observation fires on write") { fired in
            withObservationTracking {
                _ = settings.translate
            } onChange: {
                fired()
            }
            settings.translate = true
        }
    }

    @Test("a programmatic write persists to the injected store")
    func writePersistsToStore() {
        let defaults = freshDefaults()
        let settings = UserSettings(defaults: defaults)
        settings.translate = true
        settings.modelName = "openai_whisper-large-v3"
        #expect(defaults.bool(forKey: "translate"))
        #expect(defaults.string(forKey: "selectedModel") == "openai_whisper-large-v3")
    }
}
