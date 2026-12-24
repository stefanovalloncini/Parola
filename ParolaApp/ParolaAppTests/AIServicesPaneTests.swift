import Foundation
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("AI services pane", .serialized)
struct AIServicesPaneTests {

    private func makeModel(
        defaults: UserDefaults,
        keyStore: any APIKeyStore = InMemoryAPIKeyStore(),
        managed: [String: Any]? = nil
    ) -> AppModel {
        if let managed {
            defaults.set(managed, forKey: "com.apple.configuration.managed")
        }
        let bootstrap = AppBootstrap(
            mode: .test,
            library: makeTempLibraryURL("ai-services"),
            defaultsOverride: defaults,
            sideEffects: [],
            filePicker: SystemFilePicker(),
            enabledFeaturesOverride: Set(ParolaFeature.allCases),
            apiKeyStore: keyStore
        )
        return AppModel(bootstrap: bootstrap)
    }

    private func openAI() -> AIServiceConfig {
        AIServiceConfig(kind: .openAI, name: "Work OpenAI", endpoint: nil, model: "gpt-4o-mini")
    }

    private let ollamaEndpoint = URL(string: "http://127.0.0.1:11434")!

    @Test("services and the selection come back after a relaunch on the same defaults")
    func persistsAcrossLaunches() async throws {
        let defaults = temporaryDefaults()
        let service = openAI()
        let first = makeModel(defaults: defaults)
        first.acknowledgeRemoteAI()
        first.setAIServices([service])
        first.setLanguageModel(service.choice, for: .summary)

        let second = makeModel(defaults: defaults)
        #expect(second.aiServices.map(\.id) == [service.id])
        #expect(second.aiServices.first?.model == "gpt-4o-mini")
        #expect(second.languageModelSelection[.summary] == service.choice)
        #expect(second.resolvedLanguageModelChoice(for: .summary) == service.choice)
    }

    @Test("editing a service keeps the tasks that pointed at it")
    func editingKeepsSelections() throws {
        let model = makeModel(defaults: temporaryDefaults())
        model.acknowledgeRemoteAI()
        var service = openAI()
        model.setAIServices([service])
        model.setLanguageModel(service.choice, for: .prompts)

        service.model = "gpt-4.1-mini"
        model.updateAIService(service)

        #expect(model.resolvedLanguageModelChoice(for: .prompts) == service.choice)
        #expect(model.languageModelSelection[.prompts] == .cloud(provider: .openAI, model: "gpt-4.1-mini"))
    }

    @Test("a remote pick answers on device until the notice is accepted and remotely after it; a local one never waits")
    func remotePickWaitsForTheNotice() throws {
        let model = makeModel(defaults: temporaryDefaults())
        let cloud = openAI()
        let local = AIServiceConfig(kind: .ollama, name: "Ollama", endpoint: ollamaEndpoint, model: "llama3.2:3b")
        model.setAIServices([cloud, local])
        model.setLanguageModel(cloud.choice, for: .summary)
        model.setLanguageModel(local.choice, for: .prompts)

        #expect(model.languageModelSelection[.summary] == cloud.choice)
        #expect(model.resolvedLanguageModelChoice(for: .summary) == .onDevice)
        #expect(model.resolvedLanguageModelChoice(for: .prompts) == local.choice)

        model.acknowledgeRemoteAI()

        #expect(model.resolvedLanguageModelChoice(for: .summary) == cloud.choice)
    }

    @Test("a saved key lands in the key store, never in the settings")
    func keysGoToTheKeyStore() async throws {
        let defaults = temporaryDefaults()
        let keyStore = InMemoryAPIKeyStore()
        let model = makeModel(defaults: defaults, keyStore: keyStore)

        await model.saveAIService(openAI(), apiKey: "sk-secret-value")

        #expect(try await keyStore.get(for: .openAI) == "sk-secret-value")
        #expect(model.aiServices.first?.hasKey == true)
        let stored = try #require(defaults.data(forKey: "aiServices"))
        #expect(!String(decoding: stored, as: UTF8.self).contains("sk-secret-value"))
    }

    @Test("removing the last service of a kind takes its key with it")
    func removingTheLastRowDeletesTheKey() async throws {
        let keyStore = InMemoryAPIKeyStore()
        let model = makeModel(defaults: temporaryDefaults(), keyStore: keyStore)
        let second = AIServiceConfig(kind: .openAI, name: "Personal OpenAI", endpoint: nil, model: "gpt-4o")

        await model.saveAIService(openAI(), apiKey: "sk-secret-value")
        model.setAIServices(model.aiServices + [second])
        let first = try #require(model.aiServices.first)

        model.removeAIService(id: first.id)
        await settle()
        #expect(try await keyStore.get(for: .openAI) == "sk-secret-value")

        model.removeAIService(id: second.id)
        let openAIKeyCleared = await waitUntil { (try? await keyStore.get(for: .openAI)) == .some(nil) }
        #expect(openAIKeyCleared)
    }

    @Test("resetting the pane deletes every configured kind's key")
    func resettingThePaneDeletesTheKeys() async throws {
        let keyStore = InMemoryAPIKeyStore()
        let model = makeModel(defaults: temporaryDefaults(), keyStore: keyStore)

        await model.saveAIService(openAI(), apiKey: "sk-secret-value")
        await model.saveAIService(
            AIServiceConfig(kind: .groq, name: "Groq", endpoint: nil, model: "llama-3.3-70b"),
            apiKey: "gsk-secret-value"
        )

        model.forgetAIServiceKeys()

        let openAIKeyCleared = await waitUntil { (try? await keyStore.get(for: .openAI)) == .some(nil) }
        #expect(openAIKeyCleared)
        let groqKeyCleared = await waitUntil { (try? await keyStore.get(for: .groq)) == .some(nil) }
        #expect(groqKeyCleared)
    }

    @Test("the one-time notice gates remote choices only, and only until it is accepted")
    func acknowledgementGate() async throws {
        let model = makeModel(defaults: temporaryDefaults())
        let cloud = openAI().choice
        let localOllama = AIServiceConfig(kind: .ollama, name: "Ollama", endpoint: ollamaEndpoint, model: "llama3.2:3b").choice
        let remoteOllama = AIServiceConfig(
            kind: .ollama,
            name: "Box",
            endpoint: URL(string: "http://ai.example.com")!,
            model: "llama3.2:3b"
        ).choice

        #expect(model.needsRemoteAIAcknowledgement(for: cloud))
        #expect(model.needsRemoteAIAcknowledgement(for: remoteOllama))
        #expect(model.needsRemoteAIAcknowledgement(for: localOllama) == false)
        #expect(model.needsRemoteAIAcknowledgement(for: .onDevice) == false)

        model.acknowledgeRemoteAI()

        #expect(model.remoteAIAcknowledged)
        #expect(model.needsRemoteAIAcknowledgement(for: cloud) == false)

        let reopened = makeModel(defaults: model.defaults)
        #expect(reopened.remoteAIAcknowledged)
    }

    /// Takes the store's lease, installs the mocks, runs the body, and clears whether the body
    /// returns or throws. The store is process-global while swift-testing runs suites in parallel,
    /// so the lease is what stops another suite from resolving these slots mid-test.
    private func withMocks<T: Sendable>(
        _ responses: [MockLanguageModelStore.Provider: String],
        _ body: @MainActor () async throws -> T
    ) async throws -> T {
        try await MockLanguageModelStore.shared.withLease {
            await MockLanguageModelStore.shared.clear()
            for (provider, text) in responses {
                await MockLanguageModelStore.shared.install(
                    provider: provider,
                    response: MockLanguageModelResponse(text: text)
                )
            }
            do {
                let value = try await body()
                await MockLanguageModelStore.shared.clear()
                return value
            } catch {
                await MockLanguageModelStore.shared.clear()
                throw error
            }
        }
    }

    @Test("Test asks the model and reports the reply")
    func testServiceReportsTheReply() async throws {
        try await withMocks([.openAI: "OK"]) {
            let model = makeModel(defaults: temporaryDefaults())
            let service = openAI()
            model.setAIServices([service])

            let result = try #require(await model.testAIService(id: service.id))
            #expect(result.ok)
            #expect(result.message == "OK")
        }
    }

    @Test("Test reports the failure instead of pretending it worked")
    func testServiceReportsFailure() async throws {
        try await withMocks([:]) {
            let model = makeModel(defaults: temporaryDefaults())
            let service = openAI()
            model.setAIServices([service])

            let result = try #require(await model.testAIService(id: service.id))
            #expect(result.ok == false)
            #expect(!result.message.isEmpty)
        }
    }

    @Test("Keep AI on this Mac keeps every service row, pausing the remote ones; the pickers offer only what may run")
    func userSwitchPausesRemoteRows() {
        let model = makeModel(defaults: temporaryDefaults())
        let cloud = openAI()
        let ollama = AIServiceConfig(kind: .ollama, name: "Ollama", endpoint: ollamaEndpoint, model: "llama3.2:3b")
        model.setAIServices([cloud, ollama])
        #expect(!model.aiServicePaused(cloud))

        model.settings.userPrivacyMode = true
        #expect(model.listedAIServices.map(\.id) == [cloud.id, ollama.id])
        #expect(model.visibleAIServices.map(\.id) == [ollama.id])
        #expect(model.aiServicePaused(cloud))
        #expect(!model.aiServicePaused(ollama))
        #expect(model.addableAIServiceKinds == [.ollama])
    }

    @Test("testing a service Keep AI on this Mac has paused says so, and blames no organization")
    func pausedServiceTestSaysWhy() async {
        let model = makeModel(defaults: temporaryDefaults())
        let cloud = openAI()
        model.setAIServices([cloud])
        model.settings.userPrivacyMode = true
        let result = await model.testAIService(cloud, apiKey: "sk-test")
        #expect(result.ok == false)
        #expect(result.message == "Not used while AI stays on this Mac.")
    }

    @Test("managed policy hides the remote rows, tiles and picker options")
    func managedPolicyHidesRemote() throws {
        let model = makeModel(
            defaults: temporaryDefaults(),
            managed: ["disableCloudLLM": true]
        )
        let cloud = openAI()
        let ollama = AIServiceConfig(kind: .ollama, name: "Ollama", endpoint: ollamaEndpoint, model: "llama3.2:3b")
        let offBoxOllama = AIServiceConfig(
            kind: .ollama,
            name: "Box",
            endpoint: URL(string: "http://ai.example.com")!,
            model: "llama3.2:3b"
        )
        model.setAIServices([cloud, ollama, offBoxOllama])
        model.setLanguageModel(cloud.choice, for: .chat)

        #expect(model.allowsRemoteAIServices == false)
        #expect(model.listedAIServices.map(\.id) == [ollama.id])
        #expect(model.visibleAIServices.map(\.id) == [ollama.id])
        #expect(model.addableAIServiceKinds == [.ollama])
        #expect(model.resolvedLanguageModelChoice(for: .chat) == .onDevice)
    }

    // MARK: - Keys per host

    private func preset(_ preset: AIServicePreset, model name: String = "m") -> AIServiceConfig {
        var service = preset.makeService()
        service.model = name
        return service
    }

    @Test("two custom services on different hosts keep two keys, and the settings hold neither")
    func keysPerHost() async throws {
        let defaults = temporaryDefaults()
        let keyStore = InMemoryAPIKeyStore()
        let model = makeModel(defaults: defaults, keyStore: keyStore)

        await model.saveAIService(preset(.mistral), apiKey: "mistral-secret")
        await model.saveAIService(preset(.deepSeek), apiKey: "deepseek-secret")

        let mistral = try #require(AIServicePreset.mistral.makeService().keySlot)
        let deepSeek = try #require(AIServicePreset.deepSeek.makeService().keySlot)
        #expect(mistral != deepSeek)
        #expect(try await keyStore.get(for: mistral) == "mistral-secret")
        #expect(try await keyStore.get(for: deepSeek) == "deepseek-secret")
        #expect(model.aiServices.allSatisfy { $0.hasKey })
        let stored = String(decoding: try #require(defaults.data(forKey: "aiServices")), as: UTF8.self)
        #expect(!stored.contains("mistral-secret") && !stored.contains("deepseek-secret"))
    }

    @Test("removing the last row on a host deletes that host's key and no other")
    func removingTheLastRowOnAHostDeletesItsKey() async throws {
        let keyStore = InMemoryAPIKeyStore()
        let model = makeModel(defaults: temporaryDefaults(), keyStore: keyStore)
        var second = preset(.mistral, model: "large")
        second.id = UUID()

        await model.saveAIService(preset(.mistral), apiKey: "mistral-secret")
        await model.saveAIService(preset(.deepSeek), apiKey: "deepseek-secret")
        model.setAIServices(model.aiServices + [second])
        let mistralRows = model.aiServices.filter { $0.preset == .mistral }
        let mistralSlot = try #require(mistralRows.first?.keySlot)
        let deepSeekSlot = try #require(model.aiServices.first { $0.preset == .deepSeek }?.keySlot)

        model.removeAIService(id: mistralRows[0].id)
        await settle()
        #expect(try await keyStore.get(for: mistralSlot) == "mistral-secret")

        model.removeAIService(id: mistralRows[1].id)
        let mistralKeyCleared = await waitUntil { (try? await keyStore.get(for: mistralSlot)) == .some(nil) }
        #expect(mistralKeyCleared)
        #expect(try await keyStore.get(for: deepSeekSlot) == "deepseek-secret")
    }

    @Test("resetting deletes the key of every host")
    func resettingDeletesEveryHostKey() async throws {
        let keyStore = InMemoryAPIKeyStore()
        let model = makeModel(defaults: temporaryDefaults(), keyStore: keyStore)
        await model.saveAIService(preset(.mistral), apiKey: "mistral-secret")
        await model.saveAIService(preset(.xAI), apiKey: "xai-secret")
        let slots = try model.aiServices.map { try #require($0.keySlot) }

        model.forgetAIServiceKeys()

        for slot in slots {
            let cleared = await waitUntil { (try? await keyStore.get(for: slot)) == .some(nil) }
            #expect(cleared)
        }
    }

    @Test("a key stored before keys were per host moves to its own row's host, and no later service can read it")
    func sharedKeyStaysWithItsRow() async throws {
        let keyStore = InMemoryAPIKeyStore(keys: [.custom: "old-shared-key"])
        let defaults = temporaryDefaults()
        let legacy = AIServiceConfig(
            kind: .custom, name: "Work gateway", endpoint: URL(string: "https://gateway.example.com/v1")!, model: "m"
        )
        defaults.writeJSON([legacy], for: .aiServices)

        let model = makeModel(defaults: defaults, keyStore: keyStore)
        let legacyKeyAdopted = await waitUntil { (try? await keyStore.get(for: .custom)) == .some(nil) }
        #expect(legacyKeyAdopted)

        let gatewaySlot = try #require(legacy.keySlot)
        #expect(try await keyStore.get(for: gatewaySlot) == "old-shared-key")
        let mistral = preset(.mistral).endpoint!
        #expect(try await keyStore.customEndpointKey(for: mistral) == nil)
        #expect(model.aiServices.first?.hasKey == true)
    }

    @Test("a custom service added after the first launch is never given a key stored before keys were per host")
    func laterServiceGetsNoSharedKey() async throws {
        let keyStore = InMemoryAPIKeyStore(keys: [.custom: "old-shared-key"])
        let defaults = temporaryDefaults()
        let first = makeModel(defaults: defaults, keyStore: keyStore)
        first.setAIServices([AIServiceConfig(
            kind: .custom, name: "New server", endpoint: URL(string: "https://new.example.com/v1")!, model: "m"
        )])

        let model = makeModel(defaults: defaults, keyStore: keyStore)
        let service = try #require(model.aiServices.first)
        let slot = try #require(service.keySlot)
        model.setAIServices([service, AIServiceConfig(kind: .groq, name: "Groq", model: "m")])
        try await keyStore.set("groq-key", for: .groq)
        model.refreshAIServiceKeyStatus()

        #expect(await waitUntil { model.aiServices.last?.hasKey == true })
        #expect(model.aiServices.first?.hasKey == false)
        #expect(try await keyStore.get(for: slot) == nil)
    }

    @Test("a local custom endpoint is not remote and needs no notice; a hosted preset does")
    func localPresetNeedsNoNotice() throws {
        let model = makeModel(defaults: temporaryDefaults())
        let local = preset(.lmStudio)
        let hosted = preset(.mistral)

        #expect(local.choice.isRemote == false)
        #expect(model.needsRemoteAIAcknowledgement(for: local.choice) == false)
        #expect(model.needsRemoteAIAcknowledgement(for: hosted.choice))
        #expect(local.preset == .lmStudio)
        #expect(hosted.preset == .mistral)
    }

    @Test("an open chat is rebuilt when its model, its key or the privacy switch changes")
    func chatRebuildsOnServiceChanges() async throws {
        let model = makeModel(defaults: temporaryDefaults())
        model.acknowledgeRemoteAI()
        let service = openAI()
        await model.saveAIService(service, apiKey: "sk-first")
        model.setLanguageModel(service.choice, for: .chat)
        let built = model.chatSessionKey
        #expect(built.model == service.choice)

        await model.saveAIService(service, apiKey: "sk-replaced")
        let rekeyed = model.chatSessionKey
        #expect(rekeyed != built)

        model.settings.userPrivacyMode = true
        #expect(model.chatSessionKey != rekeyed)

        model.settings.userPrivacyMode = false
        model.setLanguageModel(.onDevice, for: .chat)
        #expect(model.chatSessionKey.model == .onDevice)
        #expect(model.chatSessionKey != rekeyed)
    }

    // MARK: - Managed services

    @Test("services the managed configuration names come first with the administrator's values, take a key, can't be removed and are never saved with the user's own")
    func managedServicesArePreset() async throws {
        let defaults = temporaryDefaults()
        let keyStore = InMemoryAPIKeyStore()
        let model = makeModel(defaults: defaults, keyStore: keyStore, managed: ["aiServices": [
            ["kind": "ollama", "name": "Team Ollama", "endpoint": "http://ollama.example.internal:11434", "model": "llama3.2:3b"],
            ["kind": "openai", "model": "gpt-4o-mini"],
            ["kind": "custom", "name": "No address"],
            ["kind": "somethingElse", "model": "m"],
        ]])
        let own = AIServiceConfig(kind: .groq, name: "My Groq", endpoint: nil, model: "llama-3.3-70b")
        model.setAIServices([own])

        #expect(model.aiServices.map(\.name) == ["Team Ollama", "OpenAI", "My Groq"])
        #expect(model.aiServices.map(\.isManaged) == [true, true, false])
        let team = try #require(model.aiServices.first)
        #expect(team.endpoint == URL(string: "http://ollama.example.internal:11434"))
        let stored = String(decoding: try #require(defaults.data(forKey: "aiServices")), as: UTF8.self)
        #expect(!stored.contains("Team Ollama") && stored.contains("My Groq"))

        var edited = model.aiServices[1]
        edited.model = "gpt-4.1"
        await model.saveAIService(edited, apiKey: "typed-in-settings")
        #expect(model.aiServices[1].model == "gpt-4o-mini")
        #expect(model.aiServices[1].hasKey)
        #expect(try await keyStore.get(for: .openAI) == "typed-in-settings")

        model.removeAIService(id: team.id)
        model.setAIServices([])
        #expect(model.aiServices.map(\.name) == ["Team Ollama", "OpenAI"])

        let relaunched = makeModel(defaults: defaults, keyStore: keyStore)
        #expect(relaunched.aiServices.map(\.name) == ["Team Ollama", "OpenAI"])
        let keyKnown = await waitUntil { relaunched.aiServices.first { $0.kind == .openAI }?.hasKey == true }
        #expect(keyKnown)
    }
}
