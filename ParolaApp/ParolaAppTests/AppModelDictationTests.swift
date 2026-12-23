import AppKit
import Carbon.HIToolbox
import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("AppModel dictation")
struct AppModelDictationTests {

    private func makeIsolatedDefaults() -> UserDefaults {
        temporaryDefaults()
    }

    private func makeModel() -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: makeIsolatedDefaults(), libraryURL: makeTempLibraryURL("dictation"))
        model.settings.dictationPerAppOverridesJSON = "{}"
        model.secureInputIsOn = { false }
        model.dictationController.targetReader = { await DictationController.readTarget(workflows: $0, isSecure: { false }) }
        return model
    }

    @Test("persisted dictationEnabled does not auto-start the controller during init")
    func persistedDictationEnabledDoesNotAutoStartDuringInit() {
        let defaults = makeIsolatedDefaults()
        defaults.set(true, forKey: "dictationEnabled")
        // skipBootstrap => sideEffects = [] (no .dictationHotkey), matching --test-mode.
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("dictation-init"))

        // The setting itself loads…
        #expect(model.settings.dictationEnabled == true)
        // …but the controller must NOT have started during the bulk settings read. Auto-starting
        // there builds the coordinator before wireDictationController sets appModel, so in test mode
        // it wrongly selects the real inserter (PerAppTextInserter) over CapturingTextInserter and
        // dictation output never reaches CapturedInsertionStore.
        #expect(model.dictationController.isRunning == false)
    }

    @Test("dictation model warnings flag unsuitable configurations")
    func dictationModelWarningsCases() {
        let clean = AppModel.dictationModelWarnings(
            model: "openai_whisper-tiny", useStreaming: true, language: "en", isInstalled: true)
        #expect(clean.isEmpty)

        let parakeetItalian = AppModel.dictationModelWarnings(
            model: "nvidia_parakeet-tdt-0.6b-v2", useStreaming: true, language: "it", isInstalled: true)
        #expect(parakeetItalian.contains { $0.contains("English-only") })
        #expect(!parakeetItalian.contains { $0.contains("doesn't stream") })

        let streamingOff = AppModel.dictationModelWarnings(
            model: "openai_whisper-tiny", useStreaming: false, language: nil, isInstalled: true)
        #expect(streamingOff.count == 1)
        #expect(streamingOff.first?.contains("Streaming is off") == true)

        let notInstalled = AppModel.dictationModelWarnings(
            model: "openai_whisper-large-v3_turbo", useStreaming: true, language: nil, isInstalled: false)
        #expect(notInstalled.count == 1)
        #expect(notInstalled.first?.contains("downloads") == true)

        let unknown = AppModel.dictationModelWarnings(
            model: "custom-model", useStreaming: true, language: "it", isInstalled: false)
        #expect(unknown.isEmpty, "ids outside the catalog are legacy WhisperKit dirs: they stream, and no capability or size claims apply")

        let parakeetV3Japanese = AppModel.dictationModelWarnings(
            model: "nvidia_parakeet-tdt-0.6b-v3", useStreaming: true, language: "ja", isInstalled: true)
        #expect(parakeetV3Japanese.contains { $0.contains("Japanese") })
        #expect(!parakeetV3Japanese.contains { $0.contains("English-only") })

        let parakeetV3Italian = AppModel.dictationModelWarnings(
            model: "nvidia_parakeet-tdt-0.6b-v3", useStreaming: true, language: "it", isInstalled: true)
        #expect(!parakeetV3Italian.contains { $0.contains("support") })
    }

    @Test("dictationWorkflows decodes from the per-app overrides JSON")
    func decodeWorkflows() {
        let model = makeModel()
        let payload: [String: [DictationWorkflow]] = [
            "com.apple.mail": [DictationWorkflow(promptID: "p-1", language: "en")],
        ]
        let data = DictationWorkflowMap.encode(payload)
        model.settings.dictationPerAppOverridesJSON = String(decoding: data, as: UTF8.self)

        let map = model.dictationWorkflows()

        #expect(map["com.apple.mail"]?.first?.promptID == "p-1")
        #expect(map["com.apple.mail"]?.first?.language == "en")
    }

    @Test("dictationWorkflows reuses the cache when JSON has not changed")
    func cacheReusedAcrossCalls() {
        let model = makeModel()
        model.setDictationOverridePromptID("p-id", for: "com.apple.notes")

        let first = model.dictationWorkflows()
        let second = model.dictationWorkflows()

        #expect(first["com.apple.notes"]?.first?.promptID == "p-id")
        #expect(second == first)
    }

    @Test("changing dictationPerAppOverridesJSON invalidates the cache")
    func cacheInvalidatesOnEdit() {
        let model = makeModel()
        model.setDictationOverridePromptID("first", for: "com.apple.mail")
        _ = model.dictationWorkflows()

        model.settings.dictationPerAppOverridesJSON = "{}"
        let after = model.dictationWorkflows()

        #expect(after.isEmpty)
    }

    @Test("setDictationOverridePromptID round-trips through the workflow map")
    func setPromptIDRoundTrip() {
        let model = makeModel()

        let id = Prompt.builtIns[0].id.uuidString

        model.setDictationOverridePromptID(id, for: "com.apple.Notes")

        #expect(model.dictationOverridePromptID(for: "com.apple.Notes") == id)
    }

    @Test("clearing the prompt ID removes the workflow for that bundle")
    func clearingPromptIDRemovesEntry() {
        let model = makeModel()
        model.setDictationOverridePromptID("prompt-42", for: "com.apple.Notes")

        model.setDictationOverridePromptID("", for: "com.apple.Notes")

        #expect(model.dictationWorkflows()["com.apple.Notes"] == nil)
        #expect(model.dictationOverridePromptID(for: "com.apple.Notes").isEmpty)
    }

    @Test("setDictationOverrideLanguage and read-back agree")
    func overrideLanguageRoundTrip() {
        let model = makeModel()

        model.setDictationOverrideLanguage("it", for: "com.apple.mail")

        #expect(model.dictationOverrideLanguage(for: "com.apple.mail") == "it")
    }

    @Test("setDictationOverrideInsertion stores non-default modes and returns paste otherwise")
    func overrideInsertionRoundTrip() {
        let model = makeModel()

        model.setDictationOverrideInsertion(.keystroke, for: "com.apple.mail")
        #expect(model.dictationOverrideInsertion(for: "com.apple.mail") == .keystroke)

        model.setDictationOverrideInsertion(.paste, for: "com.apple.mail")
        #expect(model.dictationOverrideInsertion(for: "com.apple.mail") == .paste)
    }

    @Test("removeDictationOverride wipes all entries for a bundle ID")
    func removeOverride() {
        let model = makeModel()
        model.setDictationOverridePromptID("prompt", for: "com.apple.mail")
        model.addDictationURLRule(for: "com.apple.mail", pattern: "gmail.com")

        model.removeDictationOverride(for: "com.apple.mail")

        #expect(model.dictationWorkflows()["com.apple.mail"] == nil)
    }

    private func seed(model: AppModel, bundleID: String, workflows: [DictationWorkflow]) {
        let data = DictationWorkflowMap.encode([bundleID: workflows])
        model.settings.dictationPerAppOverridesJSON = String(decoding: data, as: UTF8.self)
    }

    @Test("addDictationURLRule preserves existing non-empty entries for the bundle")
    func addURLRulePreservesExisting() {
        let model = makeModel()
        seed(model: model, bundleID: "com.apple.mail", workflows: [
            DictationWorkflow(promptID: "keep"),
        ])

        model.addDictationURLRule(for: "com.apple.mail", pattern: "gmail.com")

        #expect(model.defaultDictationWorkflow(for: "com.apple.mail").promptID == "keep")
    }

    @Test("addDictationURLRule persists a visible rule with the given pattern")
    func addURLRulePersistsPattern() {
        let model = makeModel()

        model.addDictationURLRule(for: "com.apple.mail", pattern: "  gmail.com  ")

        let rules = model.urlDictationRules(for: "com.apple.mail")
        #expect(rules.count == 1)
        #expect(rules.first?.urlPattern == "gmail.com")
    }

    @Test("addDictationURLRule ignores an empty pattern")
    func addURLRuleRejectsEmptyPattern() {
        let model = makeModel()

        model.addDictationURLRule(for: "com.apple.mail", pattern: "   ")

        #expect(model.dictationWorkflows()["com.apple.mail"] == nil)
    }

    @Test("registerDictationOverrideApp lists the app and survives a storage round trip")
    func registerOverrideAppSurvivesRoundTrip() {
        let model = makeModel()

        model.registerDictationOverrideApp("com.example.editor")

        #expect(model.customDictationOverrideApps().contains { $0.bundleID == "com.example.editor" })
        let reencoded = DictationWorkflowMap.decode(legacy: DictationWorkflowMap.encode(model.dictationWorkflows()))
        #expect(reencoded["com.example.editor"]?.isEmpty == false)
    }

    @Test("registerDictationOverrideApp keeps an existing override untouched")
    func registerOverrideAppKeepsExisting() {
        let model = makeModel()
        model.setDictationOverridePromptID("keep", for: "com.example.editor")

        model.registerDictationOverrideApp("com.example.editor")

        #expect(model.defaultDictationWorkflow(for: "com.example.editor").promptID == "keep")
    }

    @Test("updateDictationURLRule mutates only the matching URL-rule index")
    func updateURLRule() {
        let model = makeModel()
        seed(model: model, bundleID: "com.apple.mail", workflows: [
            DictationWorkflow(promptID: "default"),
            DictationWorkflow(urlPattern: "old.com"),
        ])

        model.updateDictationURLRule(for: "com.apple.mail", at: 0) { $0.urlPattern = "github.com" }

        let rules = model.urlDictationRules(for: "com.apple.mail")
        #expect(rules.count == 1)
        #expect(rules.first?.urlPattern == "github.com")
        #expect(model.defaultDictationWorkflow(for: "com.apple.mail").promptID == "default")
    }

    @Test("removeDictationURLRule deletes the rule at the requested visible index")
    func removeURLRule() {
        let model = makeModel()
        seed(model: model, bundleID: "com.apple.mail", workflows: [
            DictationWorkflow(urlPattern: "github.com"),
            DictationWorkflow(urlPattern: "linear.app"),
        ])

        model.removeDictationURLRule(for: "com.apple.mail", at: 0)

        let rules = model.urlDictationRules(for: "com.apple.mail")
        #expect(rules.count == 1)
        #expect(rules.first?.urlPattern == "linear.app")
    }

    @Test("customDictationOverrideApps hides the built-in seed list")
    func customAppsHideSeeds() {
        let model = makeModel()
        let seedID = AppModel.dictationOverrideApps.first!.bundleID
        model.setDictationOverridePromptID("p1", for: seedID)
        model.setDictationOverridePromptID("p2", for: "com.example.custom")

        let custom = model.customDictationOverrideApps().map(\.bundleID)

        #expect(custom.contains(seedID) == false)
        #expect(custom.contains("com.example.custom"))
    }

    @Test("defaultDictationWorkflow returns the entry without a URL pattern")
    func defaultWorkflowSkipsURLRules() {
        let model = makeModel()
        seed(model: model, bundleID: "com.apple.mail", workflows: [
            DictationWorkflow(promptID: "default-prompt"),
            DictationWorkflow(urlPattern: "github.com"),
        ])

        let workflow = model.defaultDictationWorkflow(for: "com.apple.mail")

        #expect(workflow.promptID == "default-prompt")
        #expect(workflow.urlPattern == nil)
    }

    @Test("each press builds its configuration from the current settings")
    func pipelineConfigurationReadsCurrentSettings() async {
        let model = makeModel()
        model.ruleLists.wordRules = [FindReplaceRule(find: "q three", replace: "Q3", wholeWord: true, appliesTo: .dictation)]
        model.ruleLists.snippets = [Snippet(trigger: "omw", replacement: "on my way")]
        model.settings.dictationStripSelfCorrections = true
        model.settings.dictationContextSelection = true
        model.settings.dictationPasteDelayMs = 250
        model.settings.initialPrompt = "Parola"
        model.inputDeviceUID = "usb"

        let configuration = model.dictationPipelineConfiguration()

        #expect(configuration.pasteDelayMs == 250)
        #expect(configuration.initialPrompt == "Parola")
        #expect(configuration.deviceUID == "usb")
        let out = await configuration.postProcessor.process("scratch that, q three omw")
        #expect(out == "Q3 on my way")
        let processor = (configuration.postProcessor as? CompositePostProcessor)
        #expect(processor != nil)
    }

    // @unchecked: every field is touched only under `lock`.
    private final class PressLog: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [DictationPipelineConfiguration] = []
        private var monitors = 0
        var configurations: [DictationPipelineConfiguration] { lock.withLock { items } }
        var monitorCount: Int { lock.withLock { monitors } }
        func note(_ configuration: DictationPipelineConfiguration) { lock.withLock { items.append(configuration) } }
        func noteMonitor() { lock.withLock { monitors += 1 } }
    }

    private actor ConfigurationRecorder: DictationRecorder {
        let log: PressLog
        init(log: PressLog) { self.log = log }
        func start() async throws {}
        func start(configuration: DictationPipelineConfiguration) async throws { log.note(configuration) }
        func stopAndTranscribe() async throws -> String { "text" }
    }

    private final class CountedHotkey: HotkeyMonitor {
        func start(handler: @escaping @Sendable (HotkeyEvent) -> Void) async {}
        func stop() async {}
    }

    private func pressTwice(_ model: AppModel, between change: () -> Void) async -> PressLog {
        let log = PressLog()
        model.dictationController.hotkeyFactory = { _, _ in
            log.noteMonitor()
            return CountedHotkey()
        }
        model.dictationController.recorderFactory = { _ in ConfigurationRecorder(log: log) }
        model.dictationController.inserterFactory = { CapturingTextInserter(store: CapturedInsertionStore()) }
        model.settings.dictationEnabled = true
        model.dictationController.simulatePress()
        _ = await waitUntil { log.configurations.count == 1 }
        model.dictationController.simulateRelease()
        _ = await waitUntil { model.dictationController.state == .idle }
        change()
        model.dictationController.simulatePress()
        _ = await waitUntil { log.configurations.count == 2 }
        return log
    }

    @Test("a press records from the first microphone in the order that is connected")
    func pressTakesFirstConnectedMicrophone() async {
        let model = makeModel()
        model.settings.inputDeviceOrder = [PreferredMicrophone(uid: "gone", name: "Old Mic"), PreferredMicrophone(uid: "usb", name: "USB Mic")]
        model.inputDevicesLookup = { [AudioInputDevice(uid: "built-in", name: "Built-in", isDefault: true), AudioInputDevice(uid: "usb", name: "USB Mic", isDefault: false)] }
        let log = await pressTwice(model) {}
        #expect(log.configurations[0].deviceUID == "usb")
    }

    @Test("a press on the built-in microphone under a closed lid says so on the capsule until the take ends", arguments: [true, false])
    func pressUnderClosedLid(_ lidClosed: Bool) async {
        let model = makeModel()
        model.lidIsClosed = { lidClosed }
        model.inputDevicesLookup = { [AudioInputDevice(uid: "built-in", name: "Built-in", isDefault: true, isBuiltIn: true)] }
        let log = PressLog()
        model.dictationController.hotkeyFactory = { _, _ in CountedHotkey() }
        model.dictationController.recorderFactory = { _ in ConfigurationRecorder(log: log) }
        model.dictationController.inserterFactory = { CapturingTextInserter(store: CapturedInsertionStore()) }
        model.settings.dictationEnabled = true
        model.dictationController.simulatePress()
        let pressed = await waitUntil { log.configurations.count == 1 && model.dictationController.state == .listening }
        #expect(pressed)
        let warning = model.dictationController.inputWarning
        #expect(warning == (lidClosed ? AppModel.closedLidMicrophoneMessage() : nil))
        model.dictationController.simulateRelease()
        let idle = await waitUntil { model.dictationController.state == .idle }
        #expect(idle)
        #expect(model.dictationController.inputWarning == nil)
    }

    @Test("a setting changed between two presses reaches the second take without a restart", arguments: [
        "language", "model", "streaming", "prompt", "device", "pasteDelay", "workflows", "rules", "snippets",
        "selfCorrection", "cleanupPrompt", "contextSelection", "contextClipboard", "contextScreen",
    ])
    func settingsAreReadPerPress(_ setting: String) async {
        let model = makeModel()
        await model.awaitModelListRefresh()
        let log = await pressTwice(model) {
            switch setting {
            case "language": model.settings.selectedLanguage = "it"
            case "model": model.settings.selectedModel = "openai_whisper-tiny"
            case "streaming": model.settings.useStreaming = false
            case "prompt": model.settings.initialPrompt = "Parola"
            case "device": model.inputDeviceUID = "usb"
            case "pasteDelay": model.settings.dictationPasteDelayMs = 300
            case "workflows": model.setDictationOverrideLanguage("it", for: "com.apple.mail")
            case "rules": model.ruleLists.wordRules = [FindReplaceRule(find: "teh", replace: "the", wholeWord: true, appliesTo: .dictation)]
            case "snippets": model.ruleLists.snippets = [Snippet(trigger: "omw", replacement: "on my way")]
            case "selfCorrection": model.settings.dictationStripSelfCorrections = true
            case "contextSelection": model.settings.dictationContextSelection = true
            case "contextClipboard": model.settings.dictationContextClipboard = true
            case "contextScreen": model.settings.dictationContextScreen = true
            default: model.settings.dictationCleanupPromptID = Prompt.builtIns[0].id.uuidString
            }
        }
        let first = log.configurations[0]
        let second = log.configurations[1]
        switch setting {
        case "language": #expect(first.language == nil && second.language == "it")
        case "model": #expect(second.modelName == "openai_whisper-tiny" && first.modelName != second.modelName)
        case "streaming": #expect(first.streamingEnabled && !second.streamingEnabled)
        case "prompt": #expect(first.initialPrompt == nil && second.initialPrompt == "Parola")
        case "device": #expect(first.deviceUID == nil && second.deviceUID == "usb")
        case "pasteDelay": #expect(first.pasteDelayMs == 0 && second.pasteDelayMs == 300)
        case "workflows": #expect(first.workflows.isEmpty && second.workflows["com.apple.mail"]?.first?.language == "it")
        case "rules":
            #expect(await first.postProcessor.process("teh cat") == "teh cat")
            #expect(await second.postProcessor.process("teh cat") == "the cat")
        case "snippets":
            #expect(await first.postProcessor.process("omw") == "omw")
            #expect(await second.postProcessor.process("omw") == "on my way")
        case "selfCorrection":
            #expect(await first.postProcessor.process("scratch that, hi") != "hi")
            #expect(await second.postProcessor.process("scratch that, hi") == "hi")
        case "cleanupPrompt":
            #expect((first.postProcessor as? PromptDictationProcessor)?.defaultPrompt == nil)
            #expect((second.postProcessor as? PromptDictationProcessor)?.defaultPrompt?.id == Prompt.builtIns[0].id)
        case "contextSelection":
            #expect((second.postProcessor as? PromptDictationProcessor)?.contextConfig.selectionEnabled == true)
        case "contextClipboard":
            #expect((second.postProcessor as? PromptDictationProcessor)?.contextConfig.clipboardEnabled == true)
        default:
            #expect((second.postProcessor as? PromptDictationProcessor)?.contextConfig.screenEnabled == true)
        }
        #expect(log.monitorCount == 1, "\(setting) must not restart the monitor")
        model.abortDictation()
    }

    @Test("the hotkey key, its modifiers, the mode and the enabled switch restart the monitor", arguments: ["key", "modifiers", "mode", "enabled"])
    func hotkeySettingsRestartTheMonitor(_ setting: String) async {
        let model = makeModel()
        let log = PressLog()
        model.dictationController.hotkeyFactory = { _, _ in
            log.noteMonitor()
            return CountedHotkey()
        }
        model.dictationController.recorderFactory = { _ in ConfigurationRecorder(log: log) }
        model.dictationController.inserterFactory = { CapturingTextInserter(store: CapturedInsertionStore()) }
        model.settings.dictationEnabled = true
        #expect(log.monitorCount == 1)

        switch setting {
        case "key": model.settings.dictationKeyCode = 97
        case "modifiers": model.settings.dictationKeyModifiers = Int(NSEvent.ModifierFlags.command.rawValue)
        case "mode": model.settings.dictationModeRaw = DictationMode.toggle.rawValue
        default:
            model.settings.dictationEnabled = false
            #expect(!model.dictationController.isRunning)
            model.settings.dictationEnabled = true
        }

        #expect(log.monitorCount == 2)
        model.abortDictation()
    }

    @Test("changing the dictation keycode rebinds a running session to the new key")
    func keyCodeChangeRebindsRunningSession() {
        let model = makeModel()
        model.settings.dictationEnabled = true
        #expect(model.dictationController.isRunning)
        #expect(model.dictationController.configuration?.hotkeyKeyCode == 54)  // default right ⌘

        model.settings.dictationKeyCode = 97  // F6

        #expect(model.dictationController.isRunning)
        #expect(model.dictationController.configuration?.hotkeyKeyCode == 97)

        model.stopDictation()
    }

    @Test("changing the dictation modifiers rebinds a running session with the new mask")
    func keyModifiersChangeRebindRunningSession() {
        let model = makeModel()
        model.settings.dictationEnabled = true
        #expect(model.dictationController.isRunning)
        #expect(model.dictationController.configuration?.hotkeyModifiers == [])

        model.settings.dictationKeyModifiers = Int(NSEvent.ModifierFlags.command.rawValue)

        #expect(model.dictationController.configuration?.hotkeyModifiers == .command)

        model.stopDictation()
    }

    @Test("startDictation threads the custom vocabulary prompt into the configuration")
    func startDictationThreadsInitialPrompt() {
        let model = makeModel()
        model.settings.initialPrompt = "Parola, WhisperKit, Valloncini"
        model.startDictation()
        #expect(model.dictationController.configuration?.pipeline.initialPrompt == "Parola, WhisperKit, Valloncini")
        model.stopDictation()
    }

    @Test("an empty custom vocabulary reaches the recorder as nil")
    func emptyInitialPromptBecomesNil() {
        let model = makeModel()
        model.settings.initialPrompt = ""
        model.startDictation()
        #expect(model.dictationController.configuration?.pipeline.initialPrompt == nil)
        model.stopDictation()
    }

    @Test("the recorder builds transcription options with the initial prompt")
    func recorderOptionsCarryInitialPrompt() async {
        let recorder = MicDictationRecorder(
            model: "openai_whisper-tiny",
            language: "en",
            initialPrompt: "Parola, WhisperKit"
        )
        let options = await recorder.transcriptionOptions()
        #expect(options.initialPrompt == "Parola, WhisperKit")
        #expect(options.model == "openai_whisper-tiny")
        #expect(options.language == "en")
    }

    @Test("discarding a streamed dictation cancels the take instead of decoding its tail")
    func discardCancelsTheStream() async throws {
        let spy = EndingSpy()
        let recorder = MicDictationRecorder(
            model: "openai_whisper-tiny",
            language: "en",
            makeStreamingSession: { spy }
        )
        try await recorder.start()

        await recorder.stopAndDiscard()

        #expect(await spy.ends == ["cancel"])
    }

    @Test("startDictation threads the preferred input device into the configuration")
    func startDictationThreadsInputDevice() {
        let model = makeModel()
        model.inputDeviceUID = "usb-mic-uid"
        model.startDictation()
        #expect(model.dictationController.configuration?.pipeline.deviceUID == "usb-mic-uid")
        model.stopDictation()
    }

    @Test("startDictation wires the shared media session into the configuration")
    func startDictationWiresMediaSession() async {
        let model = makeModel()
        model.settings.autoMuteWhileRecording = true
        model.settings.autoPauseMediaWhileRecording = false
        model.startDictation()

        #expect(model.dictationController.configuration?.mediaSession === model.mediaSession)
        let config = await model.dictationController.configuration?.mediaConfigProvider?()
        #expect(config == MediaSessionConfig(muteSystemAudio: true, pausePlayback: false))

        model.settings.autoMuteWhileRecording = false
        model.settings.autoPauseMediaWhileRecording = true
        let updated = await model.dictationController.configuration?.mediaConfigProvider?()
        #expect(updated == MediaSessionConfig(muteSystemAudio: false, pausePlayback: true))

        model.stopDictation()
    }

    @Test("prewarm candidate is the model only for installed streaming Whisper and Parakeet variants")
    func prewarmCandidateGates() {
        let whisper = "openai_whisper-large-v3_turbo"
        let parakeet = "nvidia_parakeet-tdt-0.6b-v2"

        #expect(AppModel.streamingPrewarmCandidate(model: whisper, useStreaming: true, isInstalled: { _ in true }) == whisper)
        #expect(AppModel.streamingPrewarmCandidate(model: whisper, useStreaming: false, isInstalled: { _ in true }) == nil)
        #expect(AppModel.streamingPrewarmCandidate(model: whisper, useStreaming: true, isInstalled: { _ in false }) == nil)
        #expect(AppModel.streamingPrewarmCandidate(model: parakeet, useStreaming: true, isInstalled: { _ in true }) == parakeet)
        #expect(
            AppModel.streamingPrewarmCandidate(model: "legacy-dir", useStreaming: true, isInstalled: { _ in true }) == "legacy-dir",
            "installed ids outside the catalog are legacy WhisperKit dirs and stream"
        )
        #expect(AppModel.streamingPrewarmCandidate(model: "legacy-dir", useStreaming: true, isInstalled: { _ in false }) == nil)
    }

    @Test("model download progress shows each reading and clears at completion")
    func downloadProgressShowsAndClears() {
        let model = makeModel()
        model.dictationController.recorderFactory = { _ in IntentStubRecorder() }
        model.settings.dictationEnabled = true
        let controller = model.dictationController

        controller.noteModelDownloadProgress(0.421)
        #expect(controller.modelDownloadProgress == 0.421)

        controller.noteModelDownloadProgress(0.43)
        #expect(controller.modelDownloadProgress == 0.43)

        controller.noteModelDownloadProgress(1.0)
        #expect(controller.modelDownloadProgress == nil)
        model.abortDictation()
    }

    @Test("stopping dictation clears a stale download progress")
    func stopClearsDownloadProgress() {
        let model = makeModel()
        model.dictationController.recorderFactory = { _ in IntentStubRecorder() }
        model.settings.dictationEnabled = true
        let controller = model.dictationController
        controller.noteModelDownloadProgress(0.5)
        #expect(controller.modelDownloadProgress == 0.5)

        controller.stop()

        #expect(controller.modelDownloadProgress == nil)
    }

    @Test("a launch keeps F5 for someone who dictates with it, once, and leaves a fresh install on right Command")
    func launchKeepsF5ForDictationUsers() {
        let defaults = makeIsolatedDefaults()
        defaults.set(true, forKey: "dictationEnabled")
        let kept = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("dictation-f5"))
        #expect(kept.settings.dictationKeyCode == 96)
        #expect(defaults.integer(forKey: "dictationKeyCode") == 96)

        defaults.removeObject(forKey: "dictationKeyCode")
        let afterReset = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("dictation-f5-reset"))
        #expect(afterReset.settings.dictationKeyCode == 54)
        #expect(defaults.object(forKey: "dictationKeyCode") == nil)

        let fresh = makeIsolatedDefaults()
        let model = AppModel(skipBootstrap: true, defaults: fresh, libraryURL: makeTempLibraryURL("dictation-f5-fresh"))
        #expect(model.settings.dictationKeyCode == 54)
        #expect(fresh.object(forKey: "dictationKeyCode") == nil)
    }

    @Test("rewriting the same hotkey values neither persists nor restarts")
    func sameHotkeyWriteIsIgnored() {
        let defaults = makeIsolatedDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("dictation-hotkey"))
        defaults.removeObject(forKey: "dictationKeyCode")
        defaults.removeObject(forKey: "dictationKeyModifiers")

        model.settings.dictationKeyCode = model.settings.dictationKeyCode
        model.settings.dictationKeyModifiers = model.settings.dictationKeyModifiers

        #expect(defaults.object(forKey: "dictationKeyCode") == nil)
        #expect(defaults.object(forKey: "dictationKeyModifiers") == nil)

        model.settings.dictationKeyCode = 105
        #expect(defaults.integer(forKey: "dictationKeyCode") == 105)
    }

    @Test("without the hotkey side effect, turning dictation on arms it on a monitor that hears no keys")
    func dictationWithoutTheHotkeyListensToNoKeys() {
        let model = makeModel()
        model.dictationController.recorderFactory = { _ in IntentStubRecorder() }

        model.settings.dictationEnabled = true
        #expect(model.dictationController.isRunning)
        #expect(model.dictationController.configuration?.listensForHotkey == false)

        model.settings.dictationKeyCode = 105
        #expect(model.dictationController.configuration?.listensForHotkey == false)
        model.abortDictation()
    }

    @Test("a press marked as an edit binds the edit, keeps no audio, and a password field is refused before anything is read")
    func editPressBindsTheEdit() async throws {
        let model = makeModel()
        let reads = OSAllocatedUnfairLock(initialState: 0)
        model.editSelectionReader = { _ in
            reads.withLock { $0 += 1 }
            return .text("A long sentence.")
        }
        model.dictationController.pressLatch.mark(.edit)
        let configuration = model.pressedPipelineConfiguration()
        #expect(!configuration.keepsAudio)
        #expect(model.dictationController.pressLatch.take() == .dictation, "the mark is taken once")
        let bind = try #require(configuration.bind)
        let binding = bind(DictationTarget(processID: 1, bundleID: "com.apple.TextEdit", isSecure: true))
        let processor = try #require(binding.postProcessor as? DictationEditProcessor)
        let processed = await processor.processReporting("shorter")
        #expect(processed.text.isEmpty)
        #expect(processed.edit == nil)
        #expect(reads.withLock { $0 } == 0)

        let plain = model.pressedPipelineConfiguration().bind?(DictationTarget(processID: 1)).postProcessor
        #expect(!(plain is DictationEditProcessor))
    }

    @Test("an edit refuses while another take is still being processed, and an unreadable selection, before any model runs")
    func editRefusesBusyAndUnreadable() async {
        let runs = OSAllocatedUnfairLock(initialState: 0)
        let messages = OSAllocatedUnfairLock<[String]>(initialState: [])
        func processor(busy: Bool, selection: EditSelection) -> DictationEditProcessor {
            DictationEditProcessor(
                target: DictationTarget(processID: 1), busy: busy, selection: { selection },
                run: { _ in runs.withLock { $0 += 1 }; return .edited("x") },
                editing: { _ in }, refused: { message in messages.withLock { $0.append(message) } }
            )
        }
        #expect(await processor(busy: true, selection: .text("a")).processReporting("shorter").text.isEmpty)
        #expect(await processor(busy: false, selection: .unreadable).processReporting("shorter").text.isEmpty)
        #expect(runs.withLock { $0 } == 0)
        #expect(messages.withLock { $0 } == [DictationEditText.busy(), DictationEditText.nothingSelected()])

        let edited = await processor(busy: false, selection: .text("  indented\n")).processReporting("shorter")
        #expect(edited.text == "  x\n")
    }

    @Test("dictation arms with Escape as its cancel key until another is recorded")
    func cancelKeyReachesTheController() {
        let model = makeModel()
        model.dictationController.recorderFactory = { _ in IntentStubRecorder() }
        model.settings.dictationEnabled = true
        #expect(model.dictationController.configuration?.cancelKeyCode == kVK_Escape)
        #expect(model.dictationController.configuration?.cancelKeyModifiers == [])

        model.settings.dictationCancelKeyCode = kVK_ANSI_Q
        model.settings.dictationCancelKeyModifiers = Int(NSEvent.ModifierFlags.option.rawValue)
        #expect(model.dictationController.configuration?.cancelKeyCode == kVK_ANSI_Q)
        #expect(model.dictationController.configuration?.cancelKeyModifiers == .option)
        model.abortDictation()
    }

    @Test("only a configuration allowed to listen gets the global key monitor")
    func hotkeyMonitorFollowsTheGate() {
        var configuration = DictationController.Configuration(
            pipeline: DictationPipelineConfiguration(modelName: "openai_whisper-tiny", postProcessor: IdentityPostProcessor()),
            hotkeyKeyCode: 96,
            mode: .pushToTalk
        )
        #expect(DictationController.hotkeyMonitor(for: configuration) is SilentHotkeyMonitor)

        func bases(_ configuration: DictationController.Configuration) -> [String] {
            let combined = DictationController.hotkeyMonitor(for: configuration) as? CombinedHotkeyMonitor
            return (combined?.monitors ?? []).map { monitor in
                let base = (monitor as? PressMarkingHotkeyMonitor)?.base
                return base.map { String(describing: type(of: $0)) } ?? "unmarked"
            }
        }

        configuration.listensForHotkey = true
        #expect(bases(configuration) == ["GlobalHotkeyMonitor", "GlobalHotkeyMonitor"], "the key, and the key with Shift for edits")

        configuration.hotkeyModifiers = [.control, .shift]
        #expect(bases(configuration) == ["GlobalHotkeyMonitor"], "a shortcut that holds Shift has no Shift edit")

        configuration.editKeyCode = kVK_ANSI_E
        configuration.editKeyModifiers = [.control, .option]
        #expect(bases(configuration) == ["GlobalHotkeyMonitor", "GlobalHotkeyMonitor"], "the Edit by Voice key")
        configuration.editKeyCode = DictationEditTrigger.noKey

        configuration.questionKeyCode = kVK_ANSI_A
        configuration.questionKeyModifiers = [.control, .option]
        #expect(bases(configuration) == ["GlobalHotkeyMonitor", "GlobalHotkeyMonitor"], "the Ask by Voice key")
        configuration.questionKeyCode = DictationEditTrigger.noKey

        configuration.translateKeyCode = kVK_ANSI_T
        configuration.translateKeyModifiers = [.control, .option]
        #expect(bases(configuration) == ["GlobalHotkeyMonitor", "GlobalHotkeyMonitor"], "the Dictate and Translate key")
        configuration.translateKeyCode = DictationEditTrigger.noKey

        configuration.hotkeyModifiers = []
        configuration.hotkeyKeyCode = 54
        #expect(bases(configuration) == ["LoneModifierMonitor"])

        configuration.mouseButton = 3
        #expect(bases(configuration) == ["LoneModifierMonitor", "MouseButtonMonitor"])

        configuration.mouseButton = 1
        #expect(bases(configuration) == ["LoneModifierMonitor"])
    }

    @Test("without their side effect, no system-wide shortcut installs a key monitor")
    func systemShortcutsStayOffWithoutTheSideEffect() async {
        let model = makeModel()
        model.settings.micHotkeyEnabled = true
        model.settings.captionsHotkeyEnabled = true
        model.settings.scratchpadHotkeyEnabled = true
        let controllers = SystemShortcut.allCases.map { SystemShortcutController($0) }
        for controller in controllers {
            controller.monitorFactory = { _, _ in SilentHotkeyMonitor() }
            controller.bind(model)
        }
        for _ in 0..<20 { await Task.yield() }

        for controller in controllers {
            #expect(controller.monitor == nil, "\(controller.shortcut) took a key combination")
        }
    }

    @Test("stopping dictation resets the state the menu bar and the bridge read")
    func stopResetsTheModelState() {
        let model = makeModel()
        model.dictationController.recorderFactory = { _ in IntentStubRecorder() }
        model.settings.dictationEnabled = true
        model.dictationState = .transcribing

        model.stopDictation()

        #expect(model.dictationState == .idle)
        #expect(!model.dictationController.isRunning)
    }

    @Test("a settings reload that turns dictation off stops it, in test mode too")
    func reloadStopsDisabledDictation() {
        let defaults = makeIsolatedDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("dictation-reload"))
        model.settings.dictationPerAppOverridesJSON = "{}"
        model.dictationController.recorderFactory = { _ in IntentStubRecorder() }
        model.settings.dictationEnabled = true
        #expect(model.dictationController.isRunning)

        defaults.set(false, forKey: "dictationEnabled")
        model.reloadSettings()

        #expect(!model.settings.dictationEnabled)
        #expect(!model.dictationController.isRunning)
    }

    @Test("a bridge stop while the final transcription hangs gives up after the grace, and the hotkey answers at once")
    func stopWhileTranscribingGivesUp() async {
        let model = makeModel()
        let recorders = RecorderTally()
        model.dictationController.recorderFactory = { _ in recorders.make() }
        model.dictationController.transcriptionStopGrace = .milliseconds(50)
        model.settings.dictationEnabled = true
        model.dictationController.simulatePress()
        let listening = await waitUntil { model.dictationState == .listening }
        #expect(listening)

        model.stopDictationFromIntent()
        let transcribing = await waitUntil { model.dictationState == .transcribing }
        #expect(transcribing)

        model.stopDictationFromBridge()
        let idle = await waitUntil { model.dictationState == .idle }
        #expect(idle)
        #expect(model.dictationController.isRunning)

        model.dictationController.simulatePress()
        let listensAgain = await waitUntil { model.dictationState == .listening }
        #expect(listensAgain)
        #expect(recorders.made.count == 1, "giving up never re-arms")

        for recorder in recorders.made { await recorder.release() }
        model.abortDictation()
    }

    @Test("a stop from an intent or a link never gives up a final already under way")
    func intentStopWaitsForTheFinal() async throws {
        let model = makeModel()
        let recorders = RecorderTally()
        model.dictationController.recorderFactory = { _ in recorders.make() }
        model.dictationController.transcriptionStopGrace = .milliseconds(50)
        model.settings.dictationEnabled = true
        model.dictationController.simulatePress()
        let listening = await waitUntil { model.dictationState == .listening }
        #expect(listening)
        model.stopDictationFromIntent()
        let transcribing = await waitUntil { model.dictationState == .transcribing }
        #expect(transcribing)

        model.stopDictationFromIntent()
        try await Task.sleep(for: .milliseconds(250))
        #expect(model.dictationState == .transcribing)
        #expect(recorders.made.count == 1)

        for recorder in recorders.made { await recorder.release() }
        let backToIdle = await waitUntil { model.dictationState == .idle }
        #expect(backToIdle)
        model.abortDictation()
    }

    @Test("Cancel drops the final at once, without the stop's grace, and the hotkey answers at once")
    func cancelDropsTheFinalAtOnce() async {
        let model = makeModel()
        let recorders = RecorderTally()
        model.dictationController.recorderFactory = { _ in recorders.make() }
        model.dictationController.transcriptionStopGrace = .seconds(60)
        model.settings.dictationEnabled = true
        model.dictationController.simulatePress()
        let listening = await waitUntil { model.dictationState == .listening }
        #expect(listening)
        model.stopDictationFromIntent()
        let transcribing = await waitUntil { model.dictationState == .transcribing }
        #expect(transcribing)

        model.dictationController.cancelTranscription()

        let idle = await waitUntil { model.dictationState == .idle }
        #expect(idle)
        model.dictationController.simulatePress()
        let listensAgain = await waitUntil { model.dictationState == .listening }
        #expect(listensAgain)
        #expect(recorders.made.count == 1, "cancelling never re-arms")
        for recorder in recorders.made { await recorder.release() }
        model.abortDictation()
    }

    @Test("a settings restart behind a stuck take doesn't wait for it: the new coordinator answers a press")
    func restartBehindAStuckTake() async {
        let model = makeModel()
        let recorders = RecorderTally()
        let armed = ArmedMonitors()
        model.dictationController.hotkeyFactory = { _, _ in ArmedMonitor(armed) }
        model.dictationController.recorderFactory = { _ in recorders.make() }
        model.settings.dictationEnabled = true
        _ = await waitUntil { armed.started == 1 }
        model.dictationController.simulatePress()
        _ = await waitUntil { model.dictationState == .listening }
        model.stopDictationFromIntent()
        let transcribing = await waitUntil { model.dictationState == .transcribing }
        #expect(transcribing)

        model.settings.dictationKeyCode = 97
        let rearmed = await waitUntil { armed.started == 2 }
        #expect(rearmed, "the new monitor armed without waiting for the stuck take")
        model.dictationController.simulatePress()

        let listens = await waitUntil { model.dictationState == .listening }
        #expect(listens)
        for recorder in recorders.made { await recorder.release() }
        model.abortDictation()
    }

    @Test("turning dictation off hands the residency the model the last press used")
    func turnOffUnloadsTheLastPressedModel() async {
        let model = makeModel()
        let recorders = RecorderTally()
        let holder = UnloadSpy()
        model.modelResidency.attach(fileSession: UnloadSpy()) { holder }
        model.dictationController.recorderFactory = { _ in recorders.make() }
        await model.pinModel("openai_whisper-tiny")
        model.settings.dictationEnabled = true
        model.dictationController.simulatePress()
        _ = await waitUntil { model.dictationState == .listening }
        model.stopDictationFromIntent()
        let transcribing = await waitUntil { model.dictationState == .transcribing }
        #expect(transcribing)
        model.settings.selectedModel = "openai_whisper-base"

        model.settings.dictationEnabled = false

        let asked = await waitUntil { await holder.unloads == ["openai_whisper-tiny"] }
        #expect(asked)
        for recorder in recorders.made { await recorder.release() }
    }

    @Test("turning dictation off discards the take still being processed, not just its paste")
    func turnOffDiscardsQueuedTakes() async {
        let model = makeModel()
        let recorders = RecorderTally()
        model.dictationController.recorderFactory = { _ in recorders.make() }
        model.settings.dictationEnabled = true
        model.dictationController.simulatePress()
        _ = await waitUntil { model.dictationState == .listening }
        model.stopDictationFromIntent()
        let transcribing = await waitUntil { model.dictationState == .transcribing }
        #expect(transcribing)

        model.settings.dictationEnabled = false

        let discarded = await waitUntil { await recorders.made.first?.discards == 1 }
        #expect(discarded)
        for recorder in recorders.made { await recorder.release() }
    }

    @Test("the pipeline hands every take a processor whose context is scoped to its own app")
    func pipelineScopesContext() {
        let model = makeModel()
        model.settings.dictationContextSelection = true

        let processor = model.dictationPipelineConfiguration().postProcessor as? PromptDictationProcessor

        #expect(processor?.scopedContext != nil)
    }

    /// Dictation on, a final held in its recorder, and every paste recorded instead of posted.
    private func modelHoldingAFinal() async -> (AppModel, RecorderTally, CapturedInsertionStore) {
        let model = makeModel()
        let recorders = RecorderTally(text: "spoken words")
        let pasted = CapturedInsertionStore()
        model.dictationController.recorderFactory = { _ in recorders.make() }
        model.dictationController.inserterFactory = { CapturingTextInserter(store: pasted) }
        model.settings.dictationEnabled = true
        model.dictationController.simulatePress()
        let listening = await waitUntil { model.dictationState == .listening }
        #expect(listening)
        model.stopDictationFromIntent()
        let transcribing = await waitUntil { model.dictationState == .transcribing }
        #expect(transcribing)
        return (model, recorders, pasted)
    }

    @Test("turning dictation off mid-final drops it: nothing is pasted")
    func turningOffDropsThePendingFinal() async throws {
        let (model, recorders, pasted) = await modelHoldingAFinal()

        model.settings.dictationEnabled = false
        #expect(model.dictationState == .idle)
        #expect(!model.dictationController.isRunning)

        for recorder in recorders.made { await recorder.release() }
        let firstRecorderReturned = await waitUntil { await recorders.made.first?.returned == true }
        #expect(firstRecorderReturned)
        try await Task.sleep(for: .milliseconds(150))
        #expect(pasted.all().isEmpty)
    }

    @Test("a restart mid-final still pastes the last utterance")
    func restartKeepsThePendingFinal() async throws {
        let (model, recorders, pasted) = await modelHoldingAFinal()

        model.settings.dictationKeyCode = 97
        #expect(model.dictationController.isRunning)

        for recorder in recorders.made { await recorder.release() }
        let pastedSpokenWords = await waitUntil { pasted.all() == ["spoken words"] }
        #expect(pastedSpokenWords)
        model.abortDictation()
    }

    @Test("startDictationFromIntent restarts a stopped controller when already enabled")
    func intentStartsStoppedController() {
        let model = makeModel()
        model.dictationController.recorderFactory = { _ in IntentStubRecorder() }
        model.settings.dictationEnabled = true
        #expect(model.dictationController.isRunning)
        model.stopDictation()
        #expect(model.dictationController.isRunning == false)

        model.startDictationFromIntent()

        #expect(model.dictationController.isRunning)
        model.abortDictation()
    }

    @Test("a browser that refuses Automation is the one its URL rules say so for")
    func deniedBrowserIsReported() async {
        let model = makeModel()
        model.browserAutomationAnswer = { $0 == "com.google.Chrome" ? .denied : .unknown }
        #expect(await model.browserDeniesAutomation("com.google.Chrome"))
        #expect(await model.browserDeniesAutomation("com.apple.Safari") == false)
    }

    @Test("quitting mid-dictation waits for the take to reach History before it says yes", .timeLimit(.minutes(1)))
    func quitWaitsForTheDictationTake() async {
        let model = makeModel()
        let recorders = RecorderTally(text: "said before quitting")
        model.dictationController.recorderFactory = { _ in recorders.make() }
        model.settings.dictationEnabled = true
        model.dictationController.simulatePress()
        #expect(await waitUntil { model.dictationState == .listening })

        var quits: Bool?
        let reply = AppDelegate.terminateReply(for: model, ask: { .keepRecording }) { quits = $0 }
        #expect(reply == .terminateLater)
        #expect(await waitUntil { model.dictationState == .transcribing })
        #expect(quits == nil, "a take still transcribing holds the quit")

        for recorder in recorders.made { await recorder.release() }
        #expect(await waitUntil { quits != nil })
        #expect(quits == true)
        #expect(model.dictationHistory.records.first?.finalText == "said before quitting")
        let stored = await model.dictationHistory.store?.load() ?? []
        #expect(stored.map(\.finalText) == ["said before quitting"], "the record is on disk before the app quits")
        model.abortDictation()
    }

    @Test("a dictation take that misses the quit's limit is logged as left behind, and the quit still says yes")
    func dictationPastTheQuitLimitIsLogged() async {
        let model = makeModel()
        let recorders = RecorderTally(text: "never reached History in time")
        model.dictationController.recorderFactory = { _ in recorders.make() }
        model.settings.dictationEnabled = true
        model.dictationController.simulatePress()
        #expect(await waitUntil { model.dictationState == .listening })
        model.dictationQuitLimit = .zero
        let sink = CapturingDiagnosticsSink()
        var quits: Bool?

        await ParolaLog.withSink(sink) {
            let reply = AppDelegate.terminateReply(for: model, ask: { .keepRecording }, backstop: QuitBackstopProbe().backstop) { quits = $0 }
            #expect(reply == .terminateLater)
            let answered = await waitUntil { quits != nil }
            #expect(answered)
        }

        #expect(quits == true)
        let errors = sink.records.filter { $0.category == .appLifecycle && $0.level == .error }
        #expect(errors.map(\.message.rendered) == ["the quit stopped waiting at its limit for a dictation take not yet in History"])
        for recorder in recorders.made { await recorder.release() }
        model.abortDictation()
    }

    @Test("a dictation press while a quit is pending is refused with the beep a take gets, and its recorder never starts")
    func pressDuringQuitIsRefused() async throws {
        let model = makeModel()
        let recorders = RecorderTally()
        model.dictationController.recorderFactory = { _ in recorders.make() }
        var beeps = 0
        model.refusalBeep = { beeps += 1 }
        model.settings.dictationModeRaw = DictationMode.pushToTalk.rawValue
        model.settings.dictationEnabled = true
        model.quitPending = true

        model.dictationController.simulatePress()

        #expect(await waitUntil { beeps == 1 || model.dictationState == .listening })
        try #require(beeps == 1)
        #expect(model.dictationState != .listening)
        model.quitPending = false
        // A press that lands while the refused start is still unwinding is ignored, so press until one takes; push-to-talk ignores the rest.
        #expect(await waitUntil {
            model.dictationController.simulatePress()
            return model.dictationState == .listening
        })
        #expect(await recorders.made.first?.starts == 1, "only a press after the quit was called off opened the recorder")
        model.abortDictation()
    }

    @Test("a quit stuck on a dictation take is answered once by its backstop, after the dictation and flush limits and a second")
    func backstopAnswersAStuckDictationQuit() async throws {
        let model = makeModel()
        let recorders = RecorderTally(text: "said as the backstop fired")
        model.dictationController.recorderFactory = { _ in recorders.make() }
        model.settings.dictationEnabled = true
        model.dictationController.simulatePress()
        #expect(await waitUntil { model.dictationState == .listening })
        let probe = QuitBackstopProbe()
        let sink = CapturingDiagnosticsSink()
        var answers: [Bool] = []

        try await ParolaLog.withSink(sink) {
            let reply = AppDelegate.terminateReply(for: model, ask: { .keepRecording }, backstop: probe.backstop) { answers.append($0) }
            try #require(reply == .terminateLater)
            #expect(probe.delay == model.dictationQuitLimit + model.quitFlushLimit + .seconds(1))
            let transcribing = await waitUntil { model.dictationState == .transcribing }
            #expect(transcribing)

            probe.fire()

            try #require(answers == [true])
            #expect(!model.quitPending)
            for recorder in recorders.made { await recorder.release() }
            let finishedLate = await waitUntil { sink.records.contains { $0.message.rendered == "the quit's work finished after its backstop had answered" } }
            #expect(finishedLate)
        }

        #expect(answers == [true])
        #expect(model.dictationHistory.records.first?.finalText == "said as the backstop fired")
        let errors = sink.records.filter { $0.category == .appLifecycle && $0.level == .error }
        #expect(errors.map(\.message.rendered) == ["the quit's backstop answered for it in phase finishingDictation"])
        model.abortDictation()
    }

    @Test("a quit while dictation is armed but idle gives its backstop the dictation limit, for a press whose take starts listening as the quit begins")
    func backstopCoversATakeStillStarting() async throws {
        let model = makeModel()
        model.dictationController.recorderFactory = { _ in IntentStubRecorder() }
        model.settings.dictationEnabled = true
        try #require(model.dictationController.isRunning)
        try #require(!model.dictationController.hasTakeInFlight)
        let probe = QuitBackstopProbe()
        var quits: Bool?

        let reply = AppDelegate.terminateReply(for: model, ask: { .keepRecording }, backstop: probe.backstop) { quits = $0 }

        try #require(reply == .terminateLater)
        #expect(probe.delay == model.dictationQuitLimit + model.quitFlushLimit + .seconds(1))
        #expect(await waitUntil { quits != nil })
        model.abortDictation()
    }

    @Test(
        "a sleep, a screen lock or another user taking the Mac ends a listening take into History without typing it",
        arguments: [NSWorkspace.willSleepNotification, SystemSleepObserver.screenLocked, NSWorkspace.sessionDidResignActiveNotification]
    )
    func lockEndsTheTakeWithoutTyping(_ event: Notification.Name) async {
        let model = makeModel()
        let pasted = CapturedInsertionStore()
        var recordersMade = 0
        model.dictationController.recorderFactory = { _ in
            recordersMade += 1
            return SaysRecorder(text: "said before the lock")
        }
        model.dictationController.inserterFactory = { CapturingTextInserter(store: pasted) }
        let workspace = NotificationCenter()
        let locks = NotificationCenter()
        let observer = SystemSleepObserver()
        observer.bind(model, to: workspace, locks: locks)
        let center = event == SystemSleepObserver.screenLocked ? locks : workspace
        model.settings.dictationEnabled = true

        await model.dictationController.holdTake()?.value
        #expect(model.dictationState == .idle, "with no take under way there is nothing to end")

        model.dictationController.simulatePress()
        #expect(await waitUntil { model.dictationState == .listening })
        center.post(name: event, object: nil)

        #expect(await waitUntil { model.dictationHistory.records.count == 1 })
        let record = model.dictationHistory.records.first
        #expect(record?.finalText == "said before the lock")
        #expect(record?.outcome == .notInserted(reason: FixedFailureText.dictationHeldForLock))
        #expect(await waitUntil { model.dictationState == .failed(FailureText.reason(FixedFailureText.dictationHeldForLock)) })
        #expect(pasted.all().isEmpty)

        await model.systemDidWake(asleepFor: 1)
        #expect(model.dictationState != .listening)
        #expect(recordersMade == 1, "waking starts no take")
        #expect(pasted.all().isEmpty)
        model.abortDictation()
    }

    @Test("a take already being transcribed when the screen locks still types")
    func lockLeavesATranscribingTakeAlone() async {
        let (model, recorders, pasted) = await modelHoldingAFinal()

        await model.dictationController.holdTake()?.value
        #expect(await waitUntil {
            for recorder in recorders.made { await recorder.release() }
            return await recorders.made.first?.returned == true
        })

        #expect(await waitUntil { pasted.all() == ["spoken words"] })
        #expect(await waitUntil { model.dictationHistory.records.first?.outcome == .inserted })
        model.abortDictation()
    }

    @Test("with History off, a take the lock ended keeps its text for the HUD's Copy")
    func heldTakeWithoutHistoryKeepsItsText() async {
        let model = makeModel()
        model.settings.dictationHistoryEnabled = false
        let pasted = CapturedInsertionStore()
        model.dictationController.recorderFactory = { _ in SaysRecorder(text: "said before the lock") }
        model.dictationController.inserterFactory = { CapturingTextInserter(store: pasted) }
        model.settings.dictationEnabled = true
        model.dictationController.simulatePress()
        #expect(await waitUntil { model.dictationState == .listening })

        model.endDictationTakeWithoutTyping()

        #expect(await waitUntil { model.dictationController.heldText == "said before the lock" })
        #expect(model.dictationController.lastRecordID == nil)
        #expect(model.dictationHistory.records.isEmpty)
        #expect(pasted.all().isEmpty)
        model.abortDictation()
    }
}

private struct SaysRecorder: DictationRecorder {
    let text: String
    func start() async throws {}
    func stopAndTranscribe() async throws -> String { text }
}

private struct IntentStubRecorder: DictationRecorder {
    func start() async throws {}
    func stopAndTranscribe() async throws -> String { "" }
}

private actor EndingSpy: StreamingTranscriber {
    private(set) var ends: [String] = []
    private var continuation: AsyncStream<StreamingEvent>.Continuation?

    func start(
        options: TranscriptionOptions,
        speakerLabeler: (any StreamingSpeakerLabeler)?,
        downloadProgress: (@Sendable (Double) -> Void)?
    ) async throws -> AsyncStream<StreamingEvent> {
        let (stream, continuation) = AsyncStream<StreamingEvent>.makeStream()
        self.continuation = continuation
        return stream
    }

    func stop() async {
        ends.append("stop")
        continuation?.finish()
    }

    func cancel() async {
        ends.append("cancel")
        continuation?.finish()
    }

    func currentModel() async -> String? { "openai_whisper-tiny" }
}

private struct IdentityPostProcessor: TextPostProcessor {
    func process(_ text: String) async -> String { text }
}

private actor StuckRecorder: DictationRecorder {
    private(set) var discards = 0

    func stopCapture() async throws -> DictationTake {
        DictationTake(finalize: { try await self.stopAndTranscribe() }, discard: { await self.noteDiscard() })
    }

    private func noteDiscard() { discards += 1 }

    private let text: String
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var returned = false
    private(set) var starts = 0

    init(text: String = "") { self.text = text }

    func start() async throws { starts += 1 }

    func stopAndTranscribe() async throws -> String {
        if !released { await withCheckedContinuation { gate = $0 } }
        returned = true
        return text
    }

    func stopAndDiscard() async {}

    /// Holds even when it comes before the final reaches the recorder, which a test that sees `.transcribing` can't rule out.
    func release() {
        released = true
        gate?.resume()
        gate = nil
    }
}

@MainActor
private final class RecorderTally {
    private let text: String
    private(set) var made: [StuckRecorder] = []

    init(text: String = "") { self.text = text }

    func make() -> StuckRecorder {
        let recorder = StuckRecorder(text: text)
        made.append(recorder)
        return recorder
    }
}

private final class ArmedMonitors: @unchecked Sendable {
    // @unchecked: `count` is touched only under `lock`.
    private let lock = NSLock()
    private var count = 0
    var started: Int { lock.withLock { count } }
    func note() { lock.withLock { count += 1 } }
}

private final class ArmedMonitor: HotkeyMonitor {
    let armed: ArmedMonitors
    init(_ armed: ArmedMonitors) { self.armed = armed }
    func start(handler: @escaping @Sendable (HotkeyEvent) -> Void) async { armed.note() }
    func stop() async {}
}

private actor UnloadSpy: LoadedModelHolder {
    private(set) var unloads: [String] = []
    func loadedModelName() async -> String? { nil }
    func unloadModel(ifLoaded name: String) async { unloads.append(name) }
    func prewarm(modelName: String) async {}
}
