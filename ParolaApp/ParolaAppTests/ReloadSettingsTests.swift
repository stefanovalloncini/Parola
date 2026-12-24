import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("reloadSettings")
struct ReloadSettingsTests {
    private func makeModel(_ defaults: UserDefaults) -> AppModel {
        AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("reload"))
    }

    @Test("re-reads changed keys into observed properties without a relaunch")
    func reReadsChangedKeys() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        #expect(model.settings.useStreaming == true)

        defaults.set(false, forKey: "useStreaming")
        defaults.set("dark", forKey: "appTheme")
        defaults.set(true, forKey: "diarize")
        model.reloadSettings()

        #expect(model.settings.useStreaming == false)
        #expect(model.settings.appTheme == "dark")
        #expect(model.settings.diarize == true)
    }

    @Test("the serif transcript switch defaults off, follows an import and falls back on a reset")
    func serifTranscriptReload() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        #expect(model.settings.serifTranscript == false)

        defaults.set(true, forKey: "serifTranscript")
        model.reloadSettings()
        #expect(model.settings.serifTranscript == true)

        defaults.removeObject(forKey: "serifTranscript")
        model.reloadSettings()
        #expect(model.settings.serifTranscript == false)
    }

    @Test("picks up appAccentColor via its storage key (which maps to appAccentRaw)")
    func accentKeyDrift() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)

        defaults.set("ocean", forKey: SettingKey.appAccentColor.rawValue)
        model.reloadSettings()

        #expect(model.settings.appAccentRaw == "ocean")
    }

    @Test("a library with no stored accent opens on the default preset")
    func unsetAccentTakesTheDefault() {
        let previous = DS.theme
        defer { DS.theme = previous }
        let defaults = temporaryDefaults()
        #expect(defaults.string(forKey: SettingKey.appAccentColor.rawValue) == nil)
        let model = makeModel(defaults)

        #expect(model.settings.appAccentRaw == ThemePreset.defaultPreset.rawValue)
        #expect(model.themeSelection == .preset(ThemePreset.defaultPreset))
        #expect(model.themeSelection.palette.accent == ThemePreset.defaultPreset.accent)
    }

    @Test("a stored Slate accent migrates to Sage once, behind a flag")
    func slateMigratesToSageOnce() {
        let previous = DS.theme
        defer { DS.theme = previous }
        let defaults = temporaryDefaults()
        defaults.set(ThemePreset.slate.rawValue, forKey: SettingKey.appAccentColor.rawValue)

        let migrated = makeModel(defaults)
        #expect(migrated.settings.appAccentRaw == ThemePreset.sage.rawValue)
        #expect(defaults.bool(forKey: "didMigrateSlateAccentToSage"))

        // A user who explicitly picks Slate again afterwards keeps it: the flag stops a second migration.
        defaults.set(ThemePreset.slate.rawValue, forKey: SettingKey.appAccentColor.rawValue)
        let afterChoosingSlateAgain = makeModel(defaults)
        #expect(afterChoosingSlateAgain.settings.appAccentRaw == ThemePreset.slate.rawValue)
    }

    /// Excludes `.slate`, migrated instead of surviving untouched — see `slateMigratesToSageOnce`.
    @Test("a stored accent survives the change of default", arguments: ThemePreset.allCases.filter { $0 != .slate })
    func storedAccentSurvives(preset: ThemePreset) {
        let previous = DS.theme
        defer { DS.theme = previous }
        let defaults = temporaryDefaults()
        defaults.set(preset.rawValue, forKey: SettingKey.appAccentColor.rawValue)
        let model = makeModel(defaults)

        #expect(model.settings.appAccentRaw == preset.rawValue)
        #expect(model.themeSelection == .preset(preset))
        #expect(model.themeSelection.palette.accent == preset.accent)
    }

    @Test("reloading to an uninstalled model resets it to a valid one (refreshModelList ran)")
    func uninstalledModelResets() async {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        await model.awaitModelListRefresh()

        defaults.set("totally-uninstalled-model", forKey: "selectedModel")
        model.reloadSettings()
        await model.awaitModelListRefresh()

        #expect(model.settings.selectedModel != "totally-uninstalled-model")
        #expect(model.availableModels.contains { $0.name == model.settings.selectedModel })
    }

    @Test("the model list lands even when the first scan has to go to disk")
    func modelListLandsAfterOffMainScan() async {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)

        model.refreshModelList()
        await model.awaitModelListRefresh()

        #expect(!model.availableModels.isEmpty)
    }

    @Test("reloadSettings syncs a changed key into its live property")
    func reloadSyncsAnyChangedKey() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        #expect(model.settings.generatesCardMetadata == true)
        #expect(model.settings.wordTimestamps == false)
        #expect(model.settings.translate == false)

        defaults.set(false, forKey: "generateCardMetadata")
        model.reloadSettings()
        #expect(model.settings.generatesCardMetadata == false)

        defaults.set(true, forKey: "wordTimestamps")
        model.reloadSettings()
        #expect(model.settings.wordTimestamps == true)

        defaults.set(true, forKey: "translate")
        model.reloadSettings()
        #expect(model.settings.translate == true)
    }

    @Test("reloading a flipped showAITitles key bumps libraryVersion so rows repaint")
    func reloadShowAITitlesBumpsLibraryVersion() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        let before = model.libraryVersion

        defaults.set(false, forKey: "showAITitles")
        model.reloadSettings()

        #expect(model.settings.showAITitles == .never)
        #expect(model.libraryVersion != before)
    }

    @Test("inputDeviceUID persists to defaults and reloadSettings re-reads it")
    func inputDeviceUIDPersistsAndReloads() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        #expect(model.inputDeviceUID == "")
        #expect(model.preferredInputDeviceUID == nil)

        model.inputDeviceUID = "BuiltInMicrophoneDevice"
        #expect(defaults.string(forKey: "inputDeviceUID") == "BuiltInMicrophoneDevice")
        #expect(model.preferredInputDeviceUID == "BuiltInMicrophoneDevice")

        defaults.set("USBAudioDevice", forKey: "inputDeviceUID")
        model.reloadSettings()
        #expect(model.inputDeviceUID == "USBAudioDevice")
        #expect(model.preferredInputDeviceUID == "USBAudioDevice")
    }

    @Test("preferredInputDeviceUID maps an empty selection to nil (system default)")
    func preferredInputDeviceUIDMapsEmptyToNil() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)

        model.inputDeviceUID = ""
        #expect(model.preferredInputDeviceUID == nil)
        model.inputDeviceUID = "SomeDevice"
        #expect(model.preferredInputDeviceUID == "SomeDevice")
        model.inputDeviceUID = ""
        #expect(model.preferredInputDeviceUID == nil)
    }

    @Test("the microphone recording options persist through their didSets")
    func recordingOptionsPersist() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)

        model.settings.recordingMaxMinutes = 30
        model.settings.recordingCountInSeconds = 3
        model.settings.autoMuteWhileRecording = true
        model.settings.autoPauseMediaWhileRecording = true

        #expect(defaults.integer(forKey: "recordingMaxMinutes") == 30)
        #expect(defaults.integer(forKey: "recordingCountInSeconds") == 3)
        #expect(defaults.bool(forKey: "autoMuteWhileRecording") == true)
        #expect(defaults.bool(forKey: "autoPauseMediaWhileRecording") == true)
    }

    @Test("reloadSettings re-reads the microphone recording options")
    func reloadReadsRecordingOptions() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        #expect(model.settings.recordingMaxMinutes == 0)
        #expect(model.settings.autoMuteWhileRecording == false)

        defaults.set(45, forKey: "recordingMaxMinutes")
        defaults.set(5, forKey: "recordingCountInSeconds")
        defaults.set(true, forKey: "autoMuteWhileRecording")
        defaults.set(true, forKey: "autoPauseMediaWhileRecording")
        model.reloadSettings()

        #expect(model.settings.recordingMaxMinutes == 45)
        #expect(model.settings.recordingCountInSeconds == 5)
        #expect(model.settings.autoMuteWhileRecording == true)
        #expect(model.settings.autoPauseMediaWhileRecording == true)
    }

    @Test("turning karaoke off leaves wordTimestamps as the user set it")
    func karaokeOffKeepsWordTimestamps() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        model.settings.wordTimestamps = true

        model.settings.karaokeHighlight = false

        #expect(model.settings.wordTimestamps == true)
        #expect(defaults.bool(forKey: "wordTimestamps") == true)
    }

    @Test("bridge reload action starts/stops only on a normal launch that wired the bridge")
    func bridgeReloadActionMatrix() {
        let bridge: Set<BootstrapSideEffect> = [.automationBridge]
        #expect(AppModel.bridgeReloadAction(sideEffects: bridge, mode: .normal, enabled: true, running: false) == .start)
        #expect(AppModel.bridgeReloadAction(sideEffects: bridge, mode: .normal, enabled: false, running: true) == .stop)
        #expect(AppModel.bridgeReloadAction(sideEffects: bridge, mode: .normal, enabled: true, running: true) == .keep)
        #expect(AppModel.bridgeReloadAction(sideEffects: bridge, mode: .normal, enabled: false, running: false) == .keep)
        #expect(AppModel.bridgeReloadAction(sideEffects: [], mode: .normal, enabled: true, running: false) == .keep)
        #expect(AppModel.bridgeReloadAction(sideEffects: bridge, mode: .test, enabled: false, running: true) == .keep)
        #expect(AppModel.bridgeReloadAction(sideEffects: bridge, mode: .test, enabled: true, running: false) == .keep)
    }

    @Test("reloadSettings leaves the test-mode bridge alone")
    func reloadKeepsTestModeBridge() {
        let defaults = temporaryDefaults()
        defaults.set(false, forKey: "automationBridgeEnabled")
        let bootstrap = AppBootstrap(
            mode: .test,
            library: makeTempLibraryURL("reload-bridge"),
            defaultsOverride: defaults,
            sideEffects: [.automationBridge],
            filePicker: TestFilePicker()
        )
        let model = AppModel(bootstrap: bootstrap)
        #expect(model.automationBridgeRunning == false)

        defaults.set(true, forKey: "automationBridgeEnabled")
        model.reloadSettings()

        #expect(model.automationBridgeRunning == false)
    }

    @Test("reloadSettings never starts the bridge when the launch didn't wire it")
    func reloadWithoutBridgeSideEffectDoesNotStart() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        defaults.set(true, forKey: "automationBridgeEnabled")

        model.reloadSettings()

        #expect(model.automationBridgeRunning == false)
    }

    @Test("reloading clears in-memory snippets once the defaults key is gone")
    func snippetsResetWhenKeyAbsent() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        model.ruleLists.snippets = [Snippet(trigger: "omw", replacement: "on my way")]

        defaults.removeObject(forKey: RuleListsController.snippetsDefaultsKey)
        model.ruleLists.loadSnippets()

        #expect(model.ruleLists.snippets.isEmpty)
    }

    @Test("reloading clears in-memory auto-export rules once the defaults key is gone")
    func autoExportRulesResetWhenKeyAbsent() {
        let defaults = temporaryDefaults()
        let model = makeModel(defaults)
        model.autoExportRules = [AutoExportRule(sourceExtensions: ["wav"], presetIDs: [ExportPreset.builtIn(for: .txt)!.id])]

        defaults.removeObject(forKey: "autoExportRules")
        model.loadAutoExportRules()

        #expect(model.autoExportRules.isEmpty)
    }
}

// resetTestState clears the process-global mock registries, so these run one at a time with the suites that install them.
extension TranscriberMockSuites {
    @MainActor
    @Suite("reloadSettings via resetTestState", .serialized)
    struct ReloadSettingsResetTests {
        @Test("resetTestState restores inputDeviceUID to the system default")
        func resetTestStateRestoresInputDevice() async throws {
            let defaults = temporaryDefaults()
            let bootstrap = AppBootstrap(
                mode: .test,
                library: makeTempLibraryURL("reset-mic"),
                defaultsOverride: defaults,
                sideEffects: [],
                filePicker: TestFilePicker()
            )
            let model = AppModel(bootstrap: bootstrap)
            let server = try ParolaAutomationServer(model: model)
            let context = AutomationContext(model: model, server: server)
            let reset = try #require(server.lifecycleCommands().first { $0.name == "resetTestState" })

            model.inputDeviceUID = "USBAudioDevice"
            #expect(model.preferredInputDeviceUID == "USBAudioDevice")

            _ = try await reset.handler(reset.validate(AutomationArgs([:])), context)
            withExtendedLifetime(server) {}

            #expect(model.inputDeviceUID == "")
            #expect(model.preferredInputDeviceUID == nil)
        }

        @Test("resetTestState restores live settings properties, not just UserDefaults")
        func resetTestStateRestoresLiveSettings() async throws {
            let defaults = temporaryDefaults()
            let bootstrap = AppBootstrap(
                mode: .test,
                library: makeTempLibraryURL("reset-live"),
                defaultsOverride: defaults,
                sideEffects: [],
                filePicker: TestFilePicker()
            )
            let model = AppModel(bootstrap: bootstrap)
            let server = try ParolaAutomationServer(model: model)
            let context = AutomationContext(model: model, server: server)
            let reset = try #require(server.lifecycleCommands().first { $0.name == "resetTestState" })

            await model.pinModel("openai_whisper-base")
            model.settings.selectedLanguage = "it"
            model.settings.translate = true
            model.settings.wordTimestamps = true

            _ = try await reset.handler(reset.validate(AutomationArgs([:])), context)
            withExtendedLifetime(server) {}

            #expect(model.settings.selectedModel == ModelCatalog.defaultModelID())
            #expect(model.settings.selectedLanguage == nil)
            #expect(model.settings.translate == false)
            #expect(model.settings.wordTimestamps == false)
        }

        @Test("resetTestState restores the microphone recording options to their defaults")
        func resetTestStateRestoresRecordingOptions() async throws {
            let defaults = temporaryDefaults()
            let bootstrap = AppBootstrap(
                mode: .test,
                library: makeTempLibraryURL("reset-recopt"),
                defaultsOverride: defaults,
                sideEffects: [],
                filePicker: TestFilePicker()
            )
            let model = AppModel(bootstrap: bootstrap)
            let server = try ParolaAutomationServer(model: model)
            let context = AutomationContext(model: model, server: server)
            let reset = try #require(server.lifecycleCommands().first { $0.name == "resetTestState" })

            model.settings.recordingMaxMinutes = 60
            model.settings.recordingCountInSeconds = 3
            model.settings.autoMuteWhileRecording = true
            model.settings.autoPauseMediaWhileRecording = true

            _ = try await reset.handler(reset.validate(AutomationArgs([:])), context)
            withExtendedLifetime(server) {}

            #expect(model.settings.recordingMaxMinutes == 0)
            #expect(model.settings.recordingCountInSeconds == 0)
            #expect(model.settings.autoMuteWhileRecording == false)
            #expect(model.settings.autoPauseMediaWhileRecording == false)
        }
    }
}
