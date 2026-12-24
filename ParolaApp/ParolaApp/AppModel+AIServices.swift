import Foundation
import ParolaCore
import ParolaDictation

/// A model provider the user configured. `hasKey` is read back from the key store when the list
/// loads and is never written to disk; the key itself only ever lives in the store.
struct AIServiceConfig: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case openAI
        case anthropic
        case groq
        case cerebras
        case ollama
        case custom
    }

    var id: UUID
    var kind: Kind
    var name: String
    var endpoint: URL?
    var model: String
    /// The model a custom endpoint transcribes files with; nil or empty, files are never sent to it.
    var transcriptionModel: String?
    /// The largest part a custom endpoint is sent, in megabytes: nil is the default, 0 no limit.
    var largestUploadMB: Int?
    /// Default here, not just in the initializer: the synthesized decoder needs one for a property
    /// `CodingKeys` leaves out.
    var hasKey: Bool = false
    /// Set up by the managed configuration: made again at each launch and never saved with the user's rows.
    var isManaged: Bool = false

    init(
        id: UUID = UUID(),
        kind: Kind,
        name: String,
        endpoint: URL? = nil,
        model: String,
        transcriptionModel: String? = nil,
        largestUploadMB: Int? = nil,
        hasKey: Bool = false,
        isManaged: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.endpoint = endpoint
        self.model = model
        self.transcriptionModel = transcriptionModel
        self.largestUploadMB = largestUploadMB
        self.hasKey = hasKey
        self.isManaged = isManaged
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, endpoint, model, transcriptionModel, largestUploadMB
    }

    /// What this row means to the factory. A custom endpoint with no URL can't be built, so it
    /// reads as on-device and a half-finished row never sends anywhere.
    var choice: LanguageModelProviderChoice {
        switch kind {
        case .openAI, .anthropic, .groq, .cerebras:
            guard let provider = kind.providerID else { return .onDevice }
            return .cloud(provider: provider, model: model)
        case .ollama:
            return .ollama(endpoint: endpoint ?? AIServiceConfig.defaultOllamaEndpoint, model: model)
        case .custom:
            guard let endpoint else { return .onDevice }
            return .custom(baseURL: endpoint, model: model)
        }
    }

    static let defaultOllamaEndpoint = URL(string: "http://127.0.0.1:11434")!

    var preset: AIServicePreset? {
        kind == .custom ? AIServicePreset.matching(endpoint) : nil
    }

    /// Where this row's key lives. A custom endpoint's is named for its host, so two services never
    /// share one; Ollama on a machine you own asks for none.
    var keySlot: CloudLLMProviderID? {
        switch kind {
        case .ollama: return nil
        case .custom: return endpoint.flatMap { CloudLLMProviderID.customEndpoint(baseURL: $0) }
        default: return kind.providerID
        }
    }

    /// Whether a missing key is worth mentioning: a server on this Mac usually has none.
    var wantsKey: Bool {
        guard kind != .ollama else { return false }
        guard kind == .custom, let endpoint else { return true }
        return hasKey || !LanguageModelProviderChoice.isLoopback(endpoint)
    }

    /// The suffix of this row's accessibility identifiers: presets are told apart, since several rows share a kind.
    var axSlug: String { preset?.rawValue ?? kind.rawValue }

    /// The row an administrator's entry stands for, or nil when the entry can't make one: a kind this version doesn't
    /// know, a custom endpoint without its address, or no model where the kind has no default. The id follows the
    /// entry's place in the configuration. Only a custom endpoint takes the transcription fields, as in the editor.
    init?(managed entry: ManagedAIService, position: Int) {
        guard let kind = Kind.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(entry.kind) == .orderedSame }) else {
            return nil
        }
        let endpoint = kind.usesEndpoint ? entry.endpoint ?? (kind == .ollama ? Self.defaultOllamaEndpoint : nil) : nil
        let model = entry.model ?? kind.defaultModel
        guard kind != .custom || endpoint != nil, !model.isEmpty else { return nil }
        self.init(
            id: UUID(uuidString: String(format: "A1000000-0000-0000-0000-%012d", position))!,
            kind: kind,
            name: entry.name ?? (kind == .custom ? AIServicePreset.matching(endpoint)?.name : nil) ?? kind.displayName,
            endpoint: endpoint,
            model: model,
            transcriptionModel: kind == .custom ? entry.transcriptionModel : nil,
            largestUploadMB: kind == .custom ? entry.largestUploadMB : nil,
            isManaged: true
        )
    }
}

extension AIServiceConfig.Kind {
    var providerID: CloudLLMProviderID? {
        switch self {
        case .openAI: return .openAI
        case .anthropic: return .anthropic
        case .groq: return .groq
        case .cerebras: return .cerebras
        case .custom: return .custom
        case .ollama: return nil
        }
    }

    var info: CloudLLMProviderInfo? {
        providerID.flatMap { CloudLLMProviderInfo.info(for: $0) }
    }

    var displayName: String {
        switch self {
        case .openAI, .anthropic, .groq, .cerebras:
            return info?.displayName ?? rawValue
        case .ollama:
            return "Ollama"
        case .custom:
            return String(localized: "Custom endpoint")
        }
    }

    /// What the editor prefills. Ollama and a custom endpoint have none to invent: the editor
    /// fills Ollama's from the server, and a custom endpoint's model is whatever it serves.
    var defaultModel: String {
        switch self {
        case .openAI, .anthropic, .groq, .cerebras: return info?.defaultModel ?? ""
        case .ollama, .custom: return ""
        }
    }

    var apiKeyPlaceholder: String { info?.apiKeyPlaceholder ?? "" }

    var symbol: String {
        switch self {
        case .openAI: return "circle.hexagongrid"
        case .anthropic: return "asterisk"
        case .groq: return "hare"
        case .cerebras: return "brain"
        case .ollama: return "desktopcomputer"
        case .custom: return "network"
        }
    }

    var usesEndpoint: Bool { self == .ollama || self == .custom }
}

extension AppModel {

    var aiEnabled: Bool { features.isEnabled(.ai) }

    // MARK: - Loading

    /// Reads the configured services and the per-task selection, then fills in each row's key
    /// status from the key store.
    func loadAIServices() {
        if let stored = defaults.storedJSON([AIServiceConfig].self, for: .aiServices).loaded(ifAbsent: []) { setAIServices(stored) }
        setLanguageModelSelection(defaults.readJSON(LanguageModelSelection.self, for: .languageModelSelection) ?? .onDevice)
        refreshAIServiceKeyStatus()
    }

    func refreshAIServiceKeyStatus() {
        guard aiEnabled else { return }
        let services = aiServices
        let sharesOldKey = !defaults.bool(forKey: Self.keysArePerHostKey)
        if !services.contains(where: { $0.kind == .custom }) { defaults.set(true, forKey: Self.keysArePerHostKey) }
        guard !services.isEmpty else { return }
        let store = apiKeyStore
        let asksOllama = mode != .test
        Task { [weak self] in
            if sharesOldKey, await Self.adoptSharedCustomKey(for: services, in: store) {
                self?.defaults.set(true, forKey: Self.keysArePerHostKey)
            }
            let onlineBefore = services.map(\.choice.isRemote)
            for service in services where asksOllama && service.kind == .ollama && !service.choice.isRemote {
                _ = try? await OllamaCatalog.installedModels(endpoint: service.endpoint ?? AIServiceConfig.defaultOllamaEndpoint)
            }
            var found: [UUID: Bool] = [:]
            for service in services {
                guard service.keySlot != nil else { continue }
                let key: String?
                if service.kind == .custom, let endpoint = service.endpoint {
                    key = try? await store.customEndpointKey(for: endpoint)
                } else if let slot = service.keySlot {
                    key = try? await store.get(for: slot)
                } else {
                    key = nil
                }
                found[service.id] = !(key ?? "").isEmpty
            }
            guard let self else { return }
            var updated = self.aiServices
            for index in updated.indices {
                guard let has = found[updated[index].id] else { continue }
                updated[index].hasKey = has
            }
            guard updated != self.aiServices || services.map(\.choice.isRemote) != onlineBefore else { return }
            self.setAIServices(updated)
        }
    }

    /// Set once the custom rows of an older version have their own keys, or there were none: no row added after that is given the shared one.
    nonisolated static let keysArePerHostKey = "aiServiceKeysArePerHost"

    /// Before keys were kept per host, every custom endpoint read one shared key. Each custom row of that time
    /// takes its own copy and the shared slot goes. False when a copy could not be saved, so the next launch tries again.
    static func adoptSharedCustomKey(for services: [AIServiceConfig], in store: any APIKeyStore) async -> Bool {
        let stored: String?
        do { stored = try await store.get(for: .custom) } catch { return false }
        guard let shared = stored, !shared.isEmpty else { return true }
        var adopted = true
        for service in services where service.kind == .custom {
            guard let endpoint = service.endpoint, let slot = CloudLLMProviderID.customEndpoint(baseURL: endpoint) else { continue }
            if let own = try? await store.get(for: slot), !own.isEmpty { continue }
            do {
                try await store.set(shared, for: slot)
            } catch {
                adopted = false
            }
        }
        if adopted { try? await store.set(nil, for: .custom) }
        return adopted
    }

    // MARK: - The service list

    /// The one way the service list changes: the pane, the editor, the bridge and the key-status
    /// refresh all land here. A service that was edited carries its selections over with it.
    func setAIServices(_ services: [AIServiceConfig]) {
        guard aiEnabled else { return }
        let merged = Self.placingManaged(managedAIServices, before: services, current: aiServices)
        let remapped = Self.remappedSelection(languageModelSelection, from: aiServices, to: merged)
        aiServices = merged
        aiServicesRevision &+= 1
        defaults.writeJSON(merged.filter { !$0.isManaged }, for: .aiServices)
        if remapped != languageModelSelection {
            setLanguageModelSelection(remapped)
        }
        endOutdatedReplies()
    }

    /// The services the managed configuration sets up, as it sets them.
    var managedAIServices: [AIServiceConfig] {
        managedConfiguration.aiServices.enumerated().compactMap { AIServiceConfig(managed: $1, position: $0) }
    }

    /// The administrator's rows first, unchanged but for the key status they were last given, then the user's own.
    static func placingManaged(
        _ managed: [AIServiceConfig], before services: [AIServiceConfig], current: [AIServiceConfig]
    ) -> [AIServiceConfig] {
        guard !managed.isEmpty else { return services }
        let ids = Set(managed.map(\.id))
        let hasKey = Dictionary((current + services).map { ($0.id, $0.hasKey) }, uniquingKeysWith: { _, latest in latest })
        let rows = managed.map { row in
            var row = row
            row.hasKey = hasKey[row.id] ?? false
            return row
        }
        return rows + services.filter { !ids.contains($0.id) }
    }

    func addAIService(_ service: AIServiceConfig) {
        setAIServices(aiServices + [service])
    }

    func updateAIService(_ service: AIServiceConfig) {
        guard let index = aiServices.firstIndex(where: { $0.id == service.id }) else {
            addAIService(service)
            return
        }
        var updated = aiServices
        updated[index] = service
        setAIServices(updated)
    }

    /// Removing a service leaves its selections stored; they resolve back to the on-device model.
    /// The key goes with the last row that can reach it: the last of its kind, or the last on its host.
    func removeAIService(id: UUID) {
        let removed = aiService(id: id)
        guard removed?.isManaged != true else { return }
        setAIServices(aiServices.filter { $0.id != id })
        guard let removed, let slot = removed.keySlot,
              !aiServices.contains(where: { $0.keySlot == slot }) else { return }
        var slots = [slot]
        if removed.kind == .custom, !aiServices.contains(where: { $0.kind == .custom }) {
            slots.append(.custom)
        }
        Task { [apiKeyStore, slots] in
            for slot in slots { try? await apiKeyStore.set(nil, for: slot) }
        }
    }

    /// Deletes every configured service's stored key. The pane reset and the full reset call this
    /// before they clear the rows, which are the only thing naming the keys.
    func forgetAIServiceKeys() {
        var slots = Set(aiServices.compactMap(\.keySlot))
        if aiServices.contains(where: { $0.kind == .custom }) { slots.insert(.custom) }
        guard !slots.isEmpty else { return }
        Task { [apiKeyStore, slots] in
            for slot in slots {
                try? await apiKeyStore.set(nil, for: slot)
            }
        }
    }

    func aiService(id: UUID) -> AIServiceConfig? {
        aiServices.first { $0.id == id }
    }

    func aiService(for choice: LanguageModelProviderChoice) -> AIServiceConfig? {
        aiServices.first { $0.choice == choice }
    }

    /// Keeps a task pointing at the service it was pointing at when that service's model or
    /// endpoint changes under it.
    static func remappedSelection(
        _ selection: LanguageModelSelection,
        from old: [AIServiceConfig],
        to new: [AIServiceConfig]
    ) -> LanguageModelSelection {
        let newByID = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var replacements: [LanguageModelProviderChoice: LanguageModelProviderChoice] = [:]
        for service in old {
            guard let updated = newByID[service.id], updated.choice != service.choice else { continue }
            replacements[service.choice] = updated.choice
        }
        guard !replacements.isEmpty else { return selection }
        var out = selection
        for task in LanguageModelTask.allCases {
            guard let replacement = replacements[selection[task]] else { continue }
            out[task] = replacement
        }
        return out
    }

    // MARK: - The selection

    /// The one way the per-task selection changes: the pickers and the bridge call this.
    func setLanguageModelSelection(_ selection: LanguageModelSelection) {
        guard aiEnabled else { return }
        languageModelSelection = selection
        defaults.writeJSON(selection, for: .languageModelSelection)
        endOutdatedReplies()
    }

    func setLanguageModel(_ choice: LanguageModelProviderChoice, for task: LanguageModelTask) {
        var updated = languageModelSelection
        updated[task] = choice
        setLanguageModelSelection(updated)
    }

    /// The model a task actually runs on. A pick whose service was removed, one the managed
    /// policy refuses, or a remote one before the notice is accepted, reads as on-device, so a
    /// call site never throws over a stale choice.
    /// Silent: the pickers read this on every redraw, and the fallback is logged once per call
    /// in ``makeLanguageModel(for:instructions:)``.
    func resolvedLanguageModelChoice(for task: LanguageModelTask) -> LanguageModelProviderChoice {
        let choice = languageModelSelection[task]
        guard choice != .onDevice else { return .onDevice }
        if case .localModel(let id) = choice { return localModels.isInstalled(id) ? choice : .onDevice }
        guard aiService(for: choice) != nil else { return .onDevice }
        guard !(choice.isRemote && managedConfiguration.disableCloudLLM) else { return .onDevice }
        guard !needsRemoteAIAcknowledgement(for: choice) else { return .onDevice }
        return choice
    }

    // MARK: - Building models

    /// The one place a call site gets a language model: the selection, the managed policy and the
    /// key store are applied here and nowhere else. The AI job registry counts each of its calls.
    func makeLanguageModel(for task: LanguageModelTask, instructions: String?) async throws -> any LanguageModel {
        try await makeLanguageModel(for: task, instructions: instructions, about: nil)
    }

    /// `transcript` is the one the job is about: it goes to an online service in parts, and one part can say who another part names.
    func makeLanguageModel(
        for task: LanguageModelTask, instructions: String?, about transcript: Transcript?
    ) async throws -> any LanguageModel {
        let choice = resolvedLanguageModelChoice(for: task)
        if choice == .onDevice, languageModelSelection[task] != .onDevice {
            ParolaLog.notice(.ai, "\(task) answers on device: its service is gone, refused by policy or waiting for the remote AI notice")
        }
        return aiJobs.counted(try await makeLanguageModel(choice: choice, task: task, instructions: instructions, about: transcript))
    }

    /// Builds one given choice — what Test uses, with the typed key it hasn't saved yet.
    func makeLanguageModel(
        choice: LanguageModelProviderChoice,
        task: LanguageModelTask,
        instructions: String?,
        keyStore: (any APIKeyStore)? = nil,
        about transcript: Transcript? = nil
    ) async throws -> any LanguageModel {
        if case .localModel(let id) = choice {
            return try localModels.languageModel(id: id, instructions: instructions ?? LanguageModelFactory.defaultInstructions)
        }
        var selection = LanguageModelSelection()
        selection[task] = choice
        // Chat hands its transcript over in the instructions, so they are hidden like any other text.
        let exchange = choice.isRemote ? await PersonalDataHider(self).onlineExchange(about: transcript) : nil
        let model = try await LanguageModelFactory.make(
            for: task,
            selection: selection,
            instructions: await exchange?.instructions(instructions ?? LanguageModelFactory.defaultInstructions) ?? instructions,
            keyStore: keyStore ?? apiKeyStore,
            managed: managedConfiguration
        )
        return exchange.map { PersonalDataHidingModel(base: model, exchange: $0) } ?? model
    }

    /// What an open chat was built with. Any change rebuilds it, so it never keeps a model, key or remote
    /// service the user has since replaced or switched off.
    var chatSessionKey: ChatSessionKey {
        ChatSessionKey(
            entryID: selectedEntryID,
            hasTranscript: transcript != nil,
            model: resolvedLanguageModelChoice(for: .chat),
            remoteAllowed: allowsRemoteAIServices,
            servicesRevision: aiServicesRevision,
            contentID: selectedEntryID.flatMap { libraryEntry(id: $0)?.manifest.contentID },
            hidden: hiddenOnline
        )
    }

    /// What is hidden from online services; nil while nothing is.
    var hiddenOnline: PersonalDataRules? { PersonalDataHider(self).onlineRules }

    /// An answer from the library as it goes into another app.
    func outgoingAnswer(_ answer: String) async -> String { await PersonalDataHider(self).outgoing(text: answer).text }

    /// The same for an answer in Ask Library, which reads no single entry.
    var askLibrarySessionKey: ChatSessionKey {
        ChatSessionKey(
            entryID: nil,
            hasTranscript: false,
            model: resolvedLanguageModelChoice(for: .libraryQuestions),
            remoteAllowed: allowsRemoteAIServices,
            servicesRevision: aiServicesRevision,
            hidden: hiddenOnline
        )
    }

    /// Call after anything that can switch off or replace a service: no reply goes on with one the user no longer wants.
    func endOutdatedReplies() {
        aiJobs.chatReplies.endOutdated(by: chatSessionKey)
        askLibrary.endOutdated(by: askLibrarySessionKey)
    }

    /// Chat's one entry point, sized off the main actor: the on-device path keeps its condensed-context
    /// handling, and every other choice answers through a model built for it.
    func makeChatSession(
        transcript: Transcript,
        history: [ChatMessage],
        entryID: LibraryEntry.ID?
    ) async throws -> TranscriptChatSession {
        let choice = resolvedLanguageModelChoice(for: .chat)
        let digest = chatDigest(for: entryID, transcript: transcript)
        guard choice != .onDevice else {
            return try await TranscriptChat.makeSession(
                transcript: transcript, history: history, provider: .onDevice, digest: digest, features: features
            )
        }
        return try await TranscriptChat.makeSession(
            transcript: transcript,
            history: history,
            budget: TokenBudget(for: choice),
            digest: digest,
            features: features,
            makeModel: { [weak self] instructions in
                guard let self else { throw CancellationError() }
                return try await self.makeLanguageModel(for: .chat, instructions: instructions, about: transcript)
            }
        )
    }

    /// The dictation cleanup runner bound to this selection, built on the main actor and run off it; a failure names what ran, never quotes its error.
    func dictationCleanupRunner() -> @Sendable (Prompt, String) async throws -> String? {
        { [weak self] prompt, input in
            guard let self else { return nil }
            let model: any LanguageModel
            do {
                model = try await self.makeLanguageModel(for: .dictationCleanup, instructions: prompt.instructions)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw await self.dictationCleanupFailure(building: true)
            }
            do {
                return try await PromptRunner.run(prompt, on: input, model: model)
            } catch is CancellationError {
                throw CancellationError()
            } catch let cut as ReplyCutOff {
                throw cut
            } catch {
                throw await self.dictationCleanupFailure(building: false)
            }
        }
    }

    /// Runs `prompt` on `sample` as dictation clean-up would, on its model, with no app and no context read. Nothing is kept.
    func testDictationPrompt(_ prompt: Prompt, on sample: String) async -> PromptTestResult {
        let processor = PromptDictationProcessor(
            defaultPrompt: prompt, language: settings.selectedLanguage, spokenPunctuation: settings.dictationSpokenPunctuation,
            cleanupRunner: dictationCleanupRunner()
        ).targeting(nil)
        let processed = await processor.processReporting(sample)
        if let failure = processed.cleanupFailure { return PromptTestResult(text: failure.note(), failed: true) }
        return PromptTestResult(text: processed.text, failed: false)
    }

    /// What a failed cleanup tells the user, from what was picked and what actually ran: building the model, or running it.
    func dictationCleanupFailure(building: Bool) -> DictationCleanupFailure {
        let choice = resolvedLanguageModelChoice(for: .dictationCleanup)
        guard choice == .onDevice else { return .serviceFailed(service: languageModelServiceName(for: choice)) }
        guard building else { return .modelStopped }
        return languageModelSelection[.dictationCleanup] == .onDevice ? .modelUnavailable : .fallbackUnavailable
    }

    /// The window of the model `task` runs on, so a long input is split to fit it.
    func tokenBudget(for task: LanguageModelTask) -> TokenBudget {
        TokenBudget(for: resolvedLanguageModelChoice(for: task))
    }

    /// The summariser for the current selection, or nil when summaries stay on device and the
    /// service's own on-device path (structured output included) should run.
    func summaryModelMaker(
        for task: LanguageModelTask = .summary
    ) -> (@Sendable (String?, _ about: Transcript) async throws -> any LanguageModel)? {
        guard resolvedLanguageModelChoice(for: task) != .onDevice else { return nil }
        return { [weak self] instructions, transcript in
            guard let self else { throw CancellationError() }
            return try await self.makeLanguageModel(for: task, instructions: instructions, about: transcript)
        }
    }
}

/// What a prompt's Test run gave: the reply, or the clean-up's note when there was none.
struct PromptTestResult: Equatable, Sendable {
    let text: String
    let failed: Bool
}

/// What a Test run came back with: the reply, or why there wasn't one.
struct AIServiceTestResult: Equatable, Sendable {
    let ok: Bool
    let message: String
    let milliseconds: Int
}

extension AppModel {

    // MARK: - What the pane may show

    var allowsRemoteAIServices: Bool { !settings.userPrivacyMode && !managedConfiguration.disableCloudLLM }

    /// The options the pickers offer: while AI stays on this Mac, nothing that would send text off it,
    /// an Ollama pointed at another host or running a model online included.
    var visibleAIServices: [AIServiceConfig] {
        allowsRemoteAIServices ? aiServices : aiServices.filter { !$0.choice.isRemote }
    }

    /// The rows the pane lists: the user's own switch pauses the remote ones, an administrator's policy hides them.
    var listedAIServices: [AIServiceConfig] {
        managedConfiguration.policyDisablesCloudLLM ? visibleAIServices : aiServices
    }

    func aiServicePaused(_ service: AIServiceConfig) -> Bool {
        !allowsRemoteAIServices && service.choice.isRemote
    }

    var addableAIServiceKinds: [AIServiceConfig.Kind] {
        allowsRemoteAIServices ? AIServiceConfig.Kind.allCases : [.ollama]
    }

    var addableAIServicePresets: [AIServicePreset] {
        allowsRemoteAIServices ? AIServicePreset.allCases : AIServicePreset.allCases.filter(\.isLocal)
    }

    // MARK: - Saving a service

    /// The one way the editor saves: the key goes to the key store, the row to the list, and the
    /// row's key status is set from what was actually written.
    func saveAIService(_ service: AIServiceConfig, apiKey: String?) async {
        var saved = service
        if let slot = service.keySlot {
            let trimmed = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed, !trimmed.isEmpty {
                do {
                    try await apiKeyStore.set(trimmed, for: slot)
                    saved.hasKey = true
                } catch {
                    ParolaLog.error(.ai, "API key could not be saved", [.error: .error(error)])
                    saved.hasKey = false
                }
            } else if service.kind == .custom, let endpoint = service.endpoint {
                saved.hasKey = (try? await apiKeyStore.customEndpointKey(for: endpoint)).map { !$0.isEmpty } ?? false
            } else {
                saved.hasKey = (try? await apiKeyStore.get(for: slot)).map { !$0.isEmpty } ?? false
            }
        }
        updateAIService(saved)
    }

    // MARK: - The one-time notice

    /// Whether picking or saving this choice has to show the "transcripts leave this Mac" notice.
    func needsRemoteAIAcknowledgement(for choice: LanguageModelProviderChoice) -> Bool {
        choice.isRemote && !remoteAIAcknowledged
    }

    func acknowledgeRemoteAI() {
        remoteAIAcknowledged = true
        defaults.set(true, for: .remoteAIAcknowledged)
    }

    // MARK: - Test

    static let aiTestPrompt = "Reply with the single word OK."
    static let aiTestTimeout = Duration.seconds(20)

    func testAIService(id: UUID) async -> AIServiceTestResult? {
        guard let service = aiService(id: id) else { return nil }
        return await testAIService(service, apiKey: nil)
    }

    /// Asks the service one short question. `apiKey` tests a key the editor hasn't saved yet; it is
    /// handed to the model for this call only and never written anywhere.
    func testAIService(_ service: AIServiceConfig, apiKey: String?) async -> AIServiceTestResult {
        guard !aiServicePaused(service) else {
            return AIServiceTestResult(ok: false, message: String(localized: "Not used while AI stays on this Mac."), milliseconds: 0)
        }
        let trimmedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyStore: (any APIKeyStore)? = {
            guard let trimmedKey, !trimmedKey.isEmpty, let slot = service.keySlot else { return nil }
            return InMemoryAPIKeyStore(keys: [slot: trimmedKey])
        }()
        let choice = service.choice
        var outcome: AITestOutcome?
        let elapsed = await clock.measure {
            outcome = await AsyncTimeout.run(Self.aiTestTimeout, clock: clock) { [weak self] () -> AITestOutcome in
                guard let self else { return .failed("") }
                do {
                    let model = try await self.makeLanguageModel(
                        choice: choice,
                        task: .chat,
                        instructions: LanguageModelFactory.defaultInstructions,
                        keyStore: keyStore
                    )
                    return .answered(try await model.respond(to: AppModel.aiTestPrompt))
                } catch {
                    return .failed(FailureText.message(for: error))
                }
            }
        }
        let milliseconds = Int(elapsed.components.seconds * 1000
            + elapsed.components.attoseconds / 1_000_000_000_000_000)
        switch outcome {
        case .answered(let text):
            let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return AIServiceTestResult(ok: true, message: String(reply.prefix(200)), milliseconds: milliseconds)
        case .failed(let message):
            return AIServiceTestResult(ok: false, message: message, milliseconds: milliseconds)
        case nil:
            return AIServiceTestResult(
                ok: false,
                message: String(localized: "No answer within 20 seconds."),
                milliseconds: milliseconds
            )
        }
    }

    /// What one Test run produced, with the error already flattened to text so the race can carry it.
    enum AITestOutcome: Sendable {
        case answered(String)
        case failed(String)
    }

    // MARK: - Diagnostics

    /// One line per service. The name, the endpoint and the model the user typed stay out: none of
    /// them is structural.
    func aiServicesDiagnostics() -> [String] {
        aiServices.map { "\($0.kind.rawValue) key=\($0.hasKey ? "yes" : "no")" }
    }
}

extension AppModel {

    /// Whether the model picked for `task` can answer right now. A service the user configured is
    /// always worth trying, so Apple Intelligence's state only gates the on-device choice.
    func isAIAvailable(for task: LanguageModelTask) -> Bool {
        resolvedLanguageModelChoice(for: task) != .onDevice || isAIAvailable
    }

    /// What to call the model a task runs on, for a label next to its output: the service and the
    /// model it answers with, or Apple Intelligence when the task stays on this Mac.
    func languageModelLabel(for task: LanguageModelTask) -> String {
        languageModelLabel(for: resolvedLanguageModelChoice(for: task))
    }

    func languageModelLabel(for choice: LanguageModelProviderChoice) -> String {
        if case .localModel(let id) = choice, let model = LocalLanguageModel.model(id: id) { return model.displayName }
        guard choice != .onDevice, let service = aiService(for: choice) else {
            return Summary.onDeviceProvider
        }
        return service.model.isEmpty ? service.name : "\(service.name) · \(service.model)"
    }

    /// Whether a call on `choice` starts without loading a model into memory: false only for a downloaded model not loaded now.
    func languageModelIsLoaded(_ choice: LanguageModelProviderChoice) -> Bool {
        guard case .localModel(let id) = choice else { return true }
        return localModels.isLoaded(id)
    }

    /// What the picker calls the service a choice answers through; nil for Apple Intelligence and a service that's gone.
    func languageModelServiceName(for choice: LanguageModelProviderChoice) -> String? {
        if case .localModel(let id) = choice { return LocalLanguageModel.model(id: id)?.displayName }
        return aiService(for: choice)?.name
    }
}
