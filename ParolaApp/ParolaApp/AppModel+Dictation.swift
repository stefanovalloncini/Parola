import Combine
import Foundation
import SwiftUI
import AppKit
import AVFoundation
import ParolaCore
import ParolaDictation

extension AppModel {

    func dictationWorkflows() -> [String: [DictationWorkflow]] {
        let json = settings.dictationPerAppOverridesJSON
        if let cached = cachedDictationWorkflows, cached.json == json {
            return cached.map
        }
        let map: [String: [DictationWorkflow]]
        if let data = json.data(using: .utf8) {
            map = DictationWorkflowMap.decode(legacy: data)
        } else {
            map = [:]
        }
        cachedDictationWorkflows = (json, map)
        return map
    }

    func defaultDictationWorkflow(for bundleID: String) -> DictationWorkflow {
        DictationWorkflowMap.defaultWorkflow(in: dictationWorkflows(), for: bundleID) ?? DictationWorkflow()
    }

    func urlDictationRules(for bundleID: String) -> [DictationWorkflow] {
        DictationWorkflowMap.urlRules(in: dictationWorkflows(), for: bundleID)
    }

    private func writeDictationWorkflows(_ map: [String: [DictationWorkflow]]) {
        let data = DictationWorkflowMap.encode(map)
        settings.dictationPerAppOverridesJSON = String(decoding: data, as: UTF8.self)
    }

    func setDefaultDictationWorkflow(_ workflow: DictationWorkflow, for bundleID: String) {
        var map = dictationWorkflows()
        var entries = map[bundleID] ?? []
        entries.removeAll { ($0.urlPattern ?? "").isEmpty }
        var sanitized = workflow
        sanitized.urlPattern = nil
        if !sanitized.isEmpty {
            entries.insert(sanitized, at: 0)
        }
        if entries.isEmpty {
            map.removeValue(forKey: bundleID)
        } else {
            map[bundleID] = entries
        }
        writeDictationWorkflows(map)
    }

    func dictationOverridePromptID(for bundleID: String) -> String {
        guard let id = defaultDictationWorkflow(for: bundleID).promptID,
              isDictationStyle(id) else { return "" }
        return id
    }

    /// The prompt a dictation runs for a style's id, a built-in or one of the user's.
    func dictationPrompt(id: String) -> Prompt? {
        Self.dictationPrompt(id: id, userPrompts: cachedDictationUserPrompts)
    }

    nonisolated static func dictationPrompt(id: String, userPrompts: [Prompt]) -> Prompt? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        return Prompt.dictationBuiltIns.first { $0.id == uuid } ?? userPrompts.first { $0.id == uuid }
    }

    func setDictationOverridePromptID(_ promptID: String, for bundleID: String) {
        var workflow = defaultDictationWorkflow(for: bundleID)
        workflow.promptID = promptID.isEmpty ? nil : promptID
        setDefaultDictationWorkflow(workflow, for: bundleID)
    }

    func dictationOverrideLanguage(for bundleID: String) -> String {
        defaultDictationWorkflow(for: bundleID).language ?? ""
    }

    func setDictationOverrideLanguage(_ language: String, for bundleID: String) {
        var workflow = defaultDictationWorkflow(for: bundleID)
        workflow.language = language.isEmpty ? nil : language
        setDefaultDictationWorkflow(workflow, for: bundleID)
    }

    func dictationOverrideSends(for bundleID: String) -> Bool? {
        defaultDictationWorkflow(for: bundleID).sends
    }

    func setDictationOverrideSends(_ sends: Bool?, for bundleID: String) {
        var workflow = defaultDictationWorkflow(for: bundleID)
        workflow.sends = sends
        if workflow.isEmpty, !AppModel.dictationOverrideApps.contains(where: { $0.bundleID == bundleID }) {
            workflow.insertion = Self.defaultDictationInsertion(forBundleID: bundleID)
        }
        setDefaultDictationWorkflow(workflow, for: bundleID)
    }

    /// Chromium-based browsers, where a paste is unreliable, so their takes are typed unless the user picked a mode for the app.
    nonisolated static let typedByDefault: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "org.chromium.Chromium", "com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly",
        "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev", "com.microsoft.edgemac.Canary",
        "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "com.operasoftware.OperaGX",
    ]

    nonisolated static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "dev.warp.Warp-Preview",
        "com.github.wez.wezterm", "net.kovidgoyal.kitty", "org.alacritty",
    ]

    nonisolated static func isTerminal(_ bundleID: String?) -> Bool {
        bundleID.map(terminals.contains) == true
    }

    nonisolated static func defaultDictationInsertion(forBundleID bundleID: String?) -> DictationInsertionMode {
        bundleID.map(typedByDefault.contains) == true || isTerminal(bundleID) ? .keystroke : .paste
    }

    func dictationOverrideInsertion(for bundleID: String) -> DictationInsertionMode {
        defaultDictationWorkflow(for: bundleID).insertion ?? Self.defaultDictationInsertion(forBundleID: bundleID)
    }

    func setDictationOverrideInsertion(_ mode: DictationInsertionMode, for bundleID: String) {
        var workflow = defaultDictationWorkflow(for: bundleID)
        let standard = Self.defaultDictationInsertion(forBundleID: bundleID)
        workflow.insertion = (mode == standard) ? nil : mode
        // A custom-added app lives in storage only through its explicit insertion pin
        // (registerDictationOverrideApp); an all-nil workflow would drop its row.
        if workflow.isEmpty, !AppModel.dictationOverrideApps.contains(where: { $0.bundleID == bundleID }) {
            workflow.insertion = standard
        }
        setDefaultDictationWorkflow(workflow, for: bundleID)
    }

    func removeDictationOverride(for bundleID: String) {
        var map = dictationWorkflows()
        map.removeValue(forKey: bundleID)
        writeDictationWorkflows(map)
    }

    func addDictationURLRule(for bundleID: String, pattern: String) {
        let trimmed = pattern.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        var map = dictationWorkflows()
        var entries = map[bundleID] ?? []
        entries.append(DictationWorkflow(urlPattern: trimmed))
        map[bundleID] = entries
        writeDictationWorkflows(map)
        guard mode == .normal else { return }
        Task { await BrowserURLResolver.requestAutomation(for: bundleID) }
    }

    /// True when the person turned Parola off for this browser in Automation, so its URL rules never match.
    func browserDeniesAutomation(_ bundleID: String) async -> Bool {
        let answer = browserAutomationAnswer
        let reply = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: answer(bundleID)) }
        }
        return reply == .denied
    }

    func removeDictationURLRule(for bundleID: String, at index: Int) {
        var map = dictationWorkflows()
        guard var entries = map[bundleID] else { return }
        let rules = entries.enumerated().filter { !($0.element.urlPattern ?? "").isEmpty }
        guard index >= 0, index < rules.count else { return }
        let absoluteIndex = rules[index].offset
        entries.remove(at: absoluteIndex)
        if entries.isEmpty {
            map.removeValue(forKey: bundleID)
        } else {
            map[bundleID] = entries
        }
        writeDictationWorkflows(map)
    }

    func updateDictationURLRule(
        for bundleID: String,
        at index: Int,
        transform: (inout DictationWorkflow) -> Void
    ) {
        var map = dictationWorkflows()
        guard var entries = map[bundleID] else { return }
        let rules = entries.enumerated().filter { !($0.element.urlPattern ?? "").isEmpty }
        guard index >= 0, index < rules.count else { return }
        let absoluteIndex = rules[index].offset
        var workflow = entries[absoluteIndex]
        transform(&workflow)
        if workflow.isEmpty {
            entries.remove(at: absoluteIndex)
        } else {
            entries[absoluteIndex] = workflow
        }
        if entries.isEmpty {
            map.removeValue(forKey: bundleID)
        } else {
            map[bundleID] = entries
        }
        writeDictationWorkflows(map)
    }

    func presentAddDictationAppPanel() {
        Task { [weak self] in
            guard let self, let url = await filePicker.chooseApplication(
                startingAt: URL(fileURLWithPath: "/Applications"),
                message: String(localized: "Pick an app to give it a custom dictation workflow.")
            ) else { return }
            guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier else { return }
            registerDictationOverrideApp(bundleID)
        }
    }

    // An all-defaults workflow can't round-trip storage (cleaned() strips empty entries),
    // so a fresh app is pinned with its default insertion written out — same behavior as leaving it unset.
    func registerDictationOverrideApp(_ bundleID: String) {
        guard defaultDictationWorkflow(for: bundleID).isEmpty else { return }
        setDefaultDictationWorkflow(DictationWorkflow(insertion: Self.defaultDictationInsertion(forBundleID: bundleID)), for: bundleID)
    }

    func customDictationOverrideApps() -> [(bundleID: String, name: String)] {
        let seedIDs = Set(AppModel.dictationOverrideApps.map(\.bundleID))
        let map = dictationWorkflows()
        return map.keys.compactMap { bundleID -> (String, String)? in
            guard !seedIDs.contains(bundleID) else { return nil }
            let name = displayName(forBundleID: bundleID)
            return (bundleID, name)
        }.sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    private func displayName(forBundleID bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let info = Bundle(url: url)?.infoDictionary
            if let name = info?["CFBundleDisplayName"] as? String, !name.isEmpty { return name }
            if let name = info?["CFBundleName"] as? String, !name.isEmpty { return name }
            return url.deletingPathExtension().lastPathComponent
        }
        return bundleID
    }

    /// The activation key when it is one of the keys that work on their own.
    var dictationLoneKey: LoneModifierKey? {
        LoneModifierKey(keyCode: settings.dictationKeyCode, modifiers: settings.dictationModifierFlags)
    }

    /// A take already running would be torn down mid-flight by the rebind, and a half-recorded key must not arm.
    func dictationKeyRecordingChanged(_ recording: Bool) {
        if recording {
            abortDictation()
        } else if settings.dictationEnabled {
            startDictation()
        }
    }

    /// Earlier builds never stored an unchanged F5, so a launch pins it for anyone who dictates with it. Once only: a later Reset leaves the key unstored with dictation still on.
    static func keepF5DictationKey(in defaults: UserDefaults) {
        let marker = "didKeepF5DictationKey"
        guard !defaults.bool(forKey: marker) else { return }
        defaults.set(true, forKey: marker)
        guard defaults.object(forKey: SettingKey.dictationKeyCode.rawValue) == nil else { return }
        let dictates = defaults.bool(.dictationEnabled)
        let recordedAModifier = defaults.object(forKey: SettingKey.dictationKeyModifiers.rawValue) != nil
        if dictates || recordedAModifier {
            defaults.set(96, for: .dictationKeyCode)
        }
    }

    func wireDictationController() {
        dictationController.appModel = self
        if mode == .test {
            dictationController.targetReader = { workflows in
                await DictationController.readTarget(workflows: workflows, isSecure: { false })
            }
            // A sandbox never reads what another app on the Mac has selected.
            dictationController.question.readSelection = { _ in EditSelection.none }
            dictationController.question.selectionNow = { AXSelection.none }
        }
        dictationController.indicatorStyle = settings.dictationIndicatorStyle
        dictationController.inputName = { [weak self] uid in await self?.inputDeviceName(uid) }
        dictationPermissions.onAccessibilityGranted = { [weak self] in
            guard let self, self.settings.dictationEnabled, self.dictationController.isRunning else { return }
            self.restartDictation()
        }
    }

    /// A refused press is on the HUD already; while Parola is in the background it also goes in one notification per kind.
    func dictationKeyRefused(_ refusal: DictationKeyRefusal, message: String) {
        if refusal == .accessibility {
            dictationPermissions.refresh()
            dictationPermissions.beginWatchingForGrant()
        }
        guard !appIsActive(), !notifiedKeyRefusals.contains(refusal.kind) else { return }
        notifiedKeyRefusals.insert(refusal.kind)
        finishedNotifier?.post(.dictationKeyRefused(message: message))
    }

    func restartDictation() {
        guard settings.dictationEnabled, dictationController.isRunning else { return }
        stopDictation()
        startDictation()
    }

    /// The model picked for dictation, else the transcription model; the Parakeet language swap comes after, in `ModelCatalog.dictationModel`.
    var dictationPickedModel: String {
        settings.dictationModelRaw.isEmpty ? settings.selectedModel : settings.dictationModelRaw
    }

    func applyDictationModelChange() {
        guard settings.dictationEnabled, dictationController.isRunning else { return }
        prewarmDictationModel()
    }

    func reapplyDictationAfterReload() {
        let running = dictationController.configuration
        guard dictationController.isRunning,
              running?.hotkeyKeyCode == settings.dictationKeyCode,
              running?.hotkeyModifiers == settings.dictationModifierFlags,
              running?.mouseButton == settings.dictationMouseButton,
              running?.cancelKeyCode == settings.dictationCancelKeyCode,
              running?.cancelKeyModifiers == settings.dictationCancelModifierFlags,
              running?.editKeyCode == settings.dictationEditKeyCode,
              running?.editKeyModifiers == settings.dictationEditModifierFlags,
              running?.questionKeyCode == DictationEditTrigger.questionKey(settings.dictationQuestionKeyCode, features: features),
              running?.questionKeyModifiers == settings.dictationQuestionModifierFlags,
              running?.translateKeyCode == settings.dictationTranslateKeyCode,
              running?.translateKeyModifiers == settings.dictationTranslateModifierFlags,
              running?.mode == settings.dictationMode
        else {
            stopDictation()
            startDictation()
            return
        }
        applyIndicatorStyleChange()
        modelResidency.dictationArmed()
        applyDictationModelChange()
    }

    func applyDictationEnabledChange() {
        guard features.isEnabled(.dictation) else { return }
        if settings.dictationEnabled {
            dictationPermissions.refresh()
            // Gated to real launches, like prewarmDictationModel(): an ungated prompt is a modal system dialog that hangs xcodebuild test.
            if !dictationPermissions.accessibilityGranted, activeSideEffects.contains(.dictationHotkey) {
                dictationPermissions.promptForAccessibility()
                dictationPermissions.beginWatchingForGrant()
            }
            startDictation()
        } else {
            dictationPermissions.endWatchingForGrant()
            turnOffDictation()
        }
    }

    func dictationModelToRelease() -> String {
        lastDictationModel ?? dictationController.configuration?.pipeline.modelName ?? dictationPickedModel
    }

    /// Unlike a restart's stop, this drops a final still on its way: nothing is pasted once dictation is off.
    func turnOffDictation() {
        let mayBeTranscribing = dictationController.state != .idle
        let configuredModel = dictationModelToRelease()
        dictationController.discardAndStop()
        let residency = modelResidency
        let epoch = residency.warmEpoch
        dictationController.afterTeardown {
            await residency.releaseStreamingModels(ifUnchangedSince: epoch)
            await residency.releaseDictationSession(ifUnchangedSince: epoch, configuredModel: configuredModel, mayBeRunning: mayBeTranscribing)
        }
    }

    func startDictation() {
        guard features.isEnabled(.dictation) else { return }
        guard !dictationController.isRunning else { return }
        let configuration = DictationController.Configuration(
            pipeline: dictationPipelineConfiguration(),
            pipelineProvider: { [weak self] in
                await self?.pressedPipelineOnChosenInput() ?? DictationPipelineConfiguration(postProcessor: DictationNoProcessing())
            },
            hotkeyKeyCode: settings.dictationKeyCode,
            hotkeyModifiers: settings.dictationModifierFlags,
            mouseButton: settings.dictationMouseButton,
            cancelKeyCode: settings.dictationCancelKeyCode,
            cancelKeyModifiers: settings.dictationCancelModifierFlags,
            editKeyCode: settings.dictationEditKeyCode,
            editKeyModifiers: settings.dictationEditModifierFlags,
            questionKeyCode: DictationEditTrigger.questionKey(settings.dictationQuestionKeyCode, features: features),
            questionKeyModifiers: settings.dictationQuestionModifierFlags,
            translateKeyCode: settings.dictationTranslateKeyCode,
            translateKeyModifiers: settings.dictationTranslateModifierFlags,
            listensForHotkey: activeSideEffects.contains(.dictationHotkey),
            mode: settings.dictationMode,
            mediaSession: mediaSession,
            mediaConfigProvider: { [weak self] in
                await MainActor.run { self?.mediaSessionConfig(allowMute: true) ?? .none }
            },
            willListen: { [weak self] in
                guard await self?.refusesDictationForQuit() != true else { return }
                await self?.askForDictationMicrophone()
                await self?.dictationPressNeedsModel()
                await self?.readAloud.yield(to: .dictation)
            }
        )
        dictationController.indicatorStyle = settings.dictationIndicatorStyle
        dictationController.start(configuration: configuration)
        modelResidency.dictationArmed()
        prewarmDictationModel()
    }

    /// A microphone opened while macOS still asks about it stays silent, and the take would call it broken.
    private func askForDictationMicrophone() async {
        guard activeSideEffects.contains(.dictationHotkey), AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else { return }
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        dictationPermissions.refresh()
    }

    /// Warms the streaming model as soon as the dictation hotkey is armed, so the first press
    /// doesn't lose speech to the model load. Gated to real launches: test runs wire no hotkey.
    func prewarmDictationModel() {
        let residency = modelResidency
        guard let name = dictationPrewarmCandidate() else {
            let epoch = residency.warmEpoch
            dictationController.afterTeardown { await residency.releaseStreamingModels(ifUnchangedSince: epoch) }
            return
        }
        modelResidency.requestWarm(name, start: activeSideEffects.contains(.dictationHotkey))
    }

    /// A press whose model is still being warmed waits for that load, so the capsule says so meanwhile.
    func dictationPressNeedsModel() {
        guard let name = modelResidency.warmingModel, name == dictationPrewarmCandidate() else { return }
        dictationController.noteWaitingForWarm()
    }

    func dictationPrewarmCandidate() -> String? {
        let residency = modelResidency
        return AppModel.streamingPrewarmCandidate(
            model: dictationPickedModel,
            language: settings.selectedLanguage,
            useStreaming: settings.useStreaming,
            isInstalled: { residency.isInstalled($0) }
        )
    }

    /// Non-blocking advisories for the Dictation pane: some choices of dictation model degrade it
    /// (English-only, no streaming, not installed).
    nonisolated static func dictationModelWarnings(
        model: String,
        useStreaming: Bool,
        language: String?,
        isInstalled: Bool,
        whisperFallbackInstalled: Bool = false
    ) -> [String] {
        var warnings: [String] = []
        let label = modelLabel(model)
        let variant = ModelCatalog.variant(id: model)
        let languageName = language.flatMap { LanguageDisplay.name(for: $0) ?? $0 }
        if let language,
           let caps = ModelCatalog.staticCapabilities(forID: model),
           !caps.supportedLanguages.allows(language) {
            if variant?.engineID == .parakeet, whisperFallbackInstalled, let languageName {
                warnings.append(String(localized: "Parakeet can't dictate in \(languageName). Whisper will be used."))
            } else if caps.supportedLanguages.isEnglishOnly {
                warnings.append(String(localized: "\(label) is English-only. Dictation in other languages won't work."))
            } else {
                warnings.append(String(localized: "\(label) doesn't support \(languageName ?? language). Dictation in that language won't work."))
            }
        }
        if !ModelCatalog.canStream(id: model, for: .dictation) {
            warnings.append(String(localized: "\(label) doesn't stream: no live preview, and the text arrives only after processing."))
        } else if !useStreaming {
            warnings.append(String(localized: "Streaming is off in General settings, so dictation shows no live preview."))
        }
        if let variant, !isInstalled, !(variant.engineID == .parakeet && whisperFallbackInstalled) {
            warnings.append(String(localized: "\(label) isn't installed. The first dictation press downloads \(AppFormat.byteSize(variant.sizeBytes))."))
        }
        return warnings
    }

    var dictationModelWarnings: [String] {
        let choice = ModelCatalog.dictationModel(
            picked: dictationPickedModel, language: settings.selectedLanguage, isInstalled: { [modelResidency] in modelResidency.isInstalled($0) }
        )
        let filesOnly = ModelCatalog.readsFilesOnly(id: dictationPickedModel)
        let standsIn = filesOnly || choice.pickedWasGone
        let model = standsIn ? choice.model : dictationPickedModel
        let warnings = AppModel.dictationModelWarnings(
            model: model,
            useStreaming: settings.useStreaming,
            language: settings.selectedLanguage,
            isInstalled: standsIn ? modelResidency.isInstalled(model) : availableModels.first(where: { $0.name == model })?.isInstalled ?? false,
            whisperFallbackInstalled: choice.replacedParakeet
        )
        guard standsIn else { return warnings }
        let label = AppModel.modelLabel(dictationPickedModel)
        if choice.pickedWasGone {
            return [String(localized: "\(label) isn't on this Mac, so dictation uses \(AppModel.modelLabel(model)).")] + warnings
        }
        return [String(localized: "\(label) transcribes files only, so dictation uses \(AppModel.modelLabel(model)).")] + warnings
    }

    static func streamingPrewarmCandidate(
        model: String,
        language: String? = nil,
        useStreaming: Bool,
        isInstalled: (String) -> Bool
    ) -> String? {
        let name = ModelCatalog.dictationModel(picked: model, language: language, isInstalled: isInstalled).model
        guard useStreaming, ModelCatalog.canStream(id: name, for: .dictation), isInstalled(name) else { return nil }
        return name
    }


    private func currentDictationCleanupPrompt() -> Prompt? {
        dictationPrompt(id: settings.dictationCleanupPromptID)
    }

    nonisolated static func dictationProcessor(for target: DictationTarget?, pieces: DictationProcessorPieces) -> any TextPostProcessor {
        var prompt = pieces.prompt.targeting(target)
        prompt.snippets = target.flatMap {
            pieces.snippets?.targeting(appName: $0.appName, selectionSource: MacContextSource(targetProcessID: $0.processID))
        } ?? pieces.snippets
        return pieces.before.isEmpty ? prompt : CompositePostProcessor(pieces.before + [prompt])
    }

    /// `translation` is set for a take whose words go in in another language.
    func dictationProcessorPieces(withContext: Bool = true, translation: DictationTranslation? = nil) -> DictationProcessorPieces {
        let contextConfig = DictationContextConfig(
            selectionEnabled: withContext && settings.dictationContextSelection,
            clipboardEnabled: withContext && settings.dictationContextClipboard,
            screenEnabled: withContext && settings.dictationContextScreen,
            fieldEnabled: withContext && DictationContextConfig.sendsField(
                useField: settings.dictationContextField, toOnlineServices: settings.dictationContextFieldOnline,
                cleanupIsOnline: resolvedLanguageModelChoice(for: .dictationCleanup).isRemote
            )
        )
        let contextProvider: DictationContextProvider? = contextConfig.isAllDisabled
            ? nil
            : DictationContextProvider(source: MacContextSource())
        var prompt = PromptDictationProcessor(
            defaultPrompt: currentDictationCleanupPrompt(),
            workflows: dictationWorkflows(),
            triggerPrompts: cachedDictationTriggerPrompts,
            contextProvider: contextProvider,
            contextConfig: contextConfig,
            contextBudget: contextConfig.isAllDisabled ? nil : tokenBudget(for: .dictationCleanup),
            language: settings.selectedLanguage,
            spokenPunctuation: settings.dictationSpokenPunctuation,
            promptLookup: { [userPrompts = cachedDictationUserPrompts] in Self.dictationPrompt(id: $0, userPrompts: userPrompts) },
            cleanupRunner: dictationCleanupRunner()
        )
        prompt.scopedContext = { DictationContextProvider(source: MacContextSource(targetProcessID: $0)) }
        prompt.translation = translation
        prompt.names = FindReplaceRule.keptInTranslation(ruleLists.dictationWordRules)
        prompt.translation?.kept = prompt.names
        prompt.fitsApp = settings.dictationCleanupPromptID == DictationModePreset.fitsAppID
        prompt.canCleanUp = dictationCanCleanUp
        var before: [any TextPostProcessor] = []
        if settings.dictationStripSelfCorrections {
            before.append(SelfCorrectionCleaner())
        }
        let words = FindReplacePostProcessor(rules: ruleLists.dictationWordRules, hits: ruleLists.wordRuleHits)
        if !words.isEmpty {
            before.append(words)
        }
        let userName = peopleController.mePerson?.name ?? NSFullUserName()
        let expander = ruleLists.snippets.contains(where: { $0.enabled }) ? ruleLists.makeSnippetExpander(userName: userName) : nil
        return DictationProcessorPieces(prompt: prompt, before: before, snippets: expander)
    }

    func dictationPipelineConfiguration(translatingInto language: String? = nil) -> DictationPipelineConfiguration {
        let pieces = dictationProcessorPieces(
            translation: language.map { dictationController.translation.translation(into: $0, spokenIn: dictationBaseLanguage()) }
        )
        let workflows = dictationWorkflows()
        let pasteDelay = max(0, min(2000, settings.dictationPasteDelayMs))
        let keepsHistory = dictationHistoryIsOn
        let send = DictationSend(pressesReturn: settings.dictationPressesReturn, endWordSends: settings.dictationEndWordSends)
        return DictationPipelineConfiguration(
            modelName: dictationPickedModel,
            language: settings.selectedLanguage,
            initialPrompt: dictationInitialPrompt(language: settings.selectedLanguage),
            deviceUID: preferredInputDeviceUID,
            streamingEnabled: settings.useStreaming,
            workflows: workflows,
            postProcessor: Self.dictationProcessor(for: nil, pieces: pieces),
            pasteDelayMs: pasteDelay,
            bind: { target in
                var inserter = Self.dictationInserter(for: target, workflows: workflows, pasteDelay: pasteDelay, keepsHistory: keepsHistory)
                let resolved = DictationWorkflowMap.resolve(in: workflows, bundleID: target?.bundleID, url: target?.url)
                inserter.send = send.overridden(by: resolved.sends)
                var pieces = pieces
                if pieces.prompt.translation != nil, inserter.send.endWordSends {
                    let spoken = SpokenSendWord()
                    pieces.prompt.translation?.withoutOrders = { spoken.taking(from: $0) }
                    inserter.spokenSend = spoken
                }
                return DictationTakeBinding(
                    postProcessor: Self.dictationProcessor(for: target, pieces: pieces), inserter: inserter, translatesInto: language
                )
            }
        )
    }

    /// A press's configuration, recording from the first microphone in the order that is connected; the capsule says when that is the built-in one under a closed lid.
    func pressedPipelineOnChosenInput() async -> DictationPipelineConfiguration {
        async let field = pressedFieldText()
        let deviceUID = await takeInputDeviceUID()
        let underLid = lidIsClosed() ? await inputIsBuiltIn(deviceUID) : false
        dictationController.noteInputWarning(underLid ? Self.closedLidMicrophoneMessage() : nil)
        dictationController.takeInputUID = deviceUID
        var configuration = pressedPipelineConfiguration()
        configuration.deviceUID = deviceUID
        let fieldWords = await field?.promptWords() ?? []
        if configuration.readsTarget, !fieldWords.isEmpty {
            configuration.initialPrompt = dictationInitialPrompt(language: configuration.language, fieldWords: fieldWords)
        }
        return configuration
    }

    /// The press waits on this before it records, so a slow app costs at most the timeout.
    private func pressedFieldText() async -> DictationFieldText? {
        guard settings.dictationContextField, !scratchpadTakeArmed else { return nil }
        let source = fieldTextSource
        return await AsyncTimeout.run(.milliseconds(150)) { await source.fieldText() } ?? nil
    }

    /// The name of the input a take on `uid` records from, or of the system default with none.
    func inputDeviceName(_ uid: String?) async -> String? {
        let lookup = inputDevicesLookup
        let devices = await Self.askCoreAudio { lookup() }
        return MicrophoneOrder.device(order: uid.map { [$0] } ?? [], connected: devices)?.name
    }

    func pressedPipelineConfiguration() -> DictationPipelineConfiguration {
        let marked = dictationController.pressLatch.take()
        let press = scratchpadTakeArmed ? .dictation : marked
        var configuration = dictationPipelineConfiguration(translatingInto: press == .translation ? settings.dictationTranslateTarget : nil)
        configuration.language = dictationBaseLanguage()
        configuration.initialPrompt = dictationInitialPrompt(language: configuration.language)
        configuration.keepsAudio = dictationHistoryKeepsAudioNow && !secureInputIsOn()
        lastDictationModel = configuration.modelName
        dictationController.notePress(press)
        switch press {
        case .edit:
            return editPressConfiguration(configuration)
        case .question:
            let words = FindReplacePostProcessor(rules: ruleLists.dictationWordRules)
            return dictationController.question.takeConfiguration(configuration, words: words)
        case .dictation, .translation:
            break
        }
        if scratchpadTakeArmed, let scratchpad {
            scratchpadTakeArmed = false
            configuration.readsTarget = false
            let processor = Self.dictationProcessor(for: nil, pieces: dictationProcessorPieces(withContext: false))
            let land: @MainActor @Sendable (String) -> Void = { [weak scratchpad] in scratchpad?.receiveTake($0) }
            configuration.bind = { _ in DictationTakeBinding(postProcessor: processor, inserter: InAppTextInserter(land: land)) }
        }
        return configuration
    }

    /// The custom vocabulary, followed by the word list's replacements and then `fieldWords` when the model the take runs on, or the one named, takes a prompt.
    func dictationInitialPrompt(language: String?, fieldWords: [String] = [], model: String? = nil) -> String? {
        let residency = modelResidency
        let model = model ?? ModelCatalog.dictationModel(
            picked: dictationPickedModel, language: language, isInstalled: { residency.isInstalled($0) }
        ).model
        let takesPrompt = ModelCatalog.staticCapabilities(forID: model)?.supportsInitialPrompt == true
        guard takesPrompt, settings.dictationCorrectionsEnabled || !fieldWords.isEmpty else {
            return settings.initialPrompt.isEmpty ? nil : settings.initialPrompt
        }
        return FindReplaceRule.vocabularyPrompt(vocabulary: settings.initialPrompt, rules: ruleLists.dictationWordRules, words: fieldWords)
    }

    /// Where a take's language starts. A rule for the app or website replaces it later, when the take resolves its target.
    func dictationBaseLanguage() -> String? {
        guard settings.dictationMatchesKeyboardLanguage, let keyboard = keyboardLanguageReader() else { return settings.selectedLanguage }
        return keyboard
    }

    func refreshDictationTriggerPrompts() async {
        let user = await promptLibrary.userPrompts
        let prompts = (Prompt.builtIns + user).filter { !$0.triggerWords.isEmpty }
        await MainActor.run {
            self.cachedDictationTriggerPrompts = prompts
            self.cachedDictationUserPrompts = user
        }
    }

    /// A quit is winding down, so a dictation take would only be cut off: its press is dropped with the beep a refused take gets.
    func refusesDictationForQuit() async -> Bool {
        guard quitPending else { return false }
        refusalBeep?()
        await dictationController.dropStartingTake()
        return true
    }

    func startDictationFromIntent(_ press: DictationPress = .dictation) {
        guard features.isEnabled(.dictation) else { return }
        if !settings.dictationEnabled {
            settings.dictationEnabled = true
        } else if !dictationController.isRunning {
            startDictation()
        }
        dictationController.pressLatch.mark(press)
        dictationController.simulatePress()
    }

    func stopDictationFromIntent() {
        dictationController.requestStop()
    }

    /// A script must not wait forever on a final that never lands, so the bridge's stop gives one up after the grace.
    func stopDictationFromBridge() {
        dictationController.requestStop(giveUpAfter: dictationController.transcriptionStopGrace)
    }

    func stopDictation() {
        dictationController.stop()
    }

    func abortDictation() {
        dictationController.abort()
    }

    func spokenPunctuationIsOn(withCleanup cleanup: Bool) -> Bool {
        settings.dictationSpokenPunctuation ?? cleanup
    }

    func applyIndicatorStyleChange() {
        dictationController.indicatorStyle = settings.dictationIndicatorStyle
    }
}

struct DictationProcessorPieces: Sendable {
    var prompt: PromptDictationProcessor
    let before: [any TextPostProcessor]
    let snippets: SnippetExpander?
}

struct DictationNoProcessing: TextPostProcessor {
    func process(_ text: String) async -> String { text }
}
