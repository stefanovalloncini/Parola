import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Bridge consent", .serialized)
struct AutomationConsentTests {

    /// Stands in for the alert: records what was asked, and holds each answer back until the test clicks.
    @MainActor
    private final class Questions {
        private(set) var reasons: [AutomationConsent.Reason] = []
        private(set) var dismissals = 0
        private var pending: [@MainActor (AutomationConsent.Answer) -> Void] = []

        var asker: AutomationConsent.Asker {
            { [self] reason, answer in
                reasons.append(reason)
                pending.append(answer)
                return { [self] in dismissals += 1 }
            }
        }

        func click(_ answer: AutomationConsent.Answer) {
            guard !pending.isEmpty else { return }
            pending.removeFirst()(answer)
        }
    }

    private struct Rig {
        let model: AppModel
        let server: ParolaAutomationServer
        let questions: Questions
        let clock: TestClock
        let liveCaptions: LiveCaptionsController
    }

    private func makeRig(mode: AppBootstrap.Mode = .normal, asksInTestMode: Bool = false) throws -> Rig {
        let clock = TestClock()
        let model = AppModel(bootstrap: AppBootstrap(
            mode: mode,
            library: makeTempLibraryURL("consent"),
            defaultsOverride: temporaryDefaults(),
            sideEffects: [],
            filePicker: TestFilePicker(),
            clock: clock,
            asksAutomationConsent: asksInTestMode,
            apiKeyStore: InMemoryAPIKeyStore(),
            deliverySecrets: InMemorySecretStore()
        ))
        let questions = Questions()
        model.automationConsent.asker = questions.asker
        let controller = LiveCaptionsController(showsPanel: false)
        controller.state = LiveCaptionsState(partial: "hello there", isActive: true)
        model.liveCaptions = controller
        return Rig(model: model, server: try ParolaAutomationServer(model: model), questions: questions, clock: clock, liveCaptions: controller)
    }

    private func captions(_ rig: Rig) async -> AutomationResponse {
        await rig.server.dispatch(id: "c", cmd: "getLiveCaptionsState", args: AutomationArgs())
    }

    private func waitForConsent(_ rig: Rig, timeoutMs: Int = 60_000) async -> AutomationResponse {
        await rig.server.dispatch(id: "w", cmd: "waitForAutomationConsent", args: AutomationArgs(["timeoutMs": .int(timeoutMs)]))
    }

    private func waited(_ answer: String, asking: Bool = false) -> AutomationValue {
        .object(["answer": .string(answer), "asking": .bool(asking)])
    }

    @Test("the first gated request asks, Allow runs it and the next one runs without asking; an ungated command never asks")
    func allowIsAskedOnce() async throws {
        let rig = try makeRig()
        let first = Task { await captions(rig) }
        let asked = await waitUntil { rig.questions.reasons.count == 1 }
        #expect(asked)
        #expect(rig.questions.reasons == [.captions])
        #expect(rig.model.automationConsent.asking)

        rig.questions.click(.allow)
        let reply = await first.value

        #expect(reply.ok)
        #expect(rig.model.automationConsent.state == .allowed)
        #expect(rig.model.automationConsent.asking == false)
        #expect(await captions(rig).ok)
        #expect(await rig.server.dispatch(id: "p", cmd: "ping", args: AutomationArgs()).ok)
        #expect(rig.questions.reasons.count == 1)
        withExtendedLifetime(rig.model) {}
    }

    @Test("Don't Allow refuses with PERMISSION, and the next request is refused without a new question until Ask Again")
    func denyIsRemembered() async throws {
        let rig = try makeRig()
        let first = Task { await captions(rig) }
        let asked = await waitUntil { rig.questions.reasons.count == 1 }
        #expect(asked)

        rig.questions.click(.deny)
        let refused = await first.value
        let again = await captions(rig)

        #expect(refused.error?.code == "PERMISSION")
        #expect(again.error?.code == "PERMISSION")
        #expect(rig.model.automationConsent.state == .denied)
        #expect(rig.questions.reasons.count == 1)

        rig.model.automationConsent.reset()
        let asksAgain = Task { await captions(rig) }
        let askedAgain = await waitUntil { rig.questions.reasons.count == 2 }
        #expect(askedAgain)
        rig.questions.click(.allow)
        #expect(await asksAgain.value.ok)
        withExtendedLifetime(rig.model) {}
    }

    @Test("two requests that arrive while the question is up share it")
    func concurrentRequestsShareOneQuestion() async throws {
        let rig = try makeRig()
        let baseline = rig.clock.sleeperCount
        let first = Task { await captions(rig) }
        let second = Task { await captions(rig) }
        let waiting = await waitUntil { rig.clock.sleeperCount == baseline + 2 }
        #expect(waiting)
        #expect(rig.questions.reasons.count == 1)

        rig.questions.click(.allow)

        #expect(await first.value.ok)
        #expect(await second.value.ok)
        #expect(rig.questions.reasons.count == 1)
        withExtendedLifetime(rig.model) {}
    }

    @Test("a request nobody answers times out after 25 s and leaves the question up")
    func unansweredRequestTimesOut() async throws {
        let rig = try makeRig()
        let baseline = rig.clock.sleeperCount
        let request = Task { await captions(rig) }
        let waiting = await waitUntil { rig.clock.sleeperCount == baseline + 1 }
        #expect(waiting)

        rig.clock.advance(by: AutomationConsent.answerLimit)
        let reply = await request.value

        #expect(reply.error?.code == "TIMEOUT")
        #expect(reply.error?.message.contains("waitForAutomationConsent") == true)
        #expect(rig.model.automationConsent.asking)
        #expect(rig.questions.dismissals == 0)

        rig.questions.click(.allow)
        #expect(await captions(rig).ok)
        #expect(rig.questions.reasons.count == 1)
        withExtendedLifetime(rig.model) {}
    }

    @Test("waitForAutomationConsent asks once, waits for the answer and replies allowed; a request arriving meanwhile shares it")
    func waitingEndsAllowed() async throws {
        let rig = try makeRig()
        let baseline = rig.clock.sleeperCount
        let waiting = Task { await waitForConsent(rig) }
        let asked = await waitUntil { rig.questions.reasons.count == 1 }
        #expect(asked)
        let request = Task { await captions(rig) }
        let both = await waitUntil { rig.clock.sleeperCount == baseline + 2 }
        #expect(both)

        rig.questions.click(.allow)

        #expect(await waiting.value.result == waited("allowed"))
        #expect(await request.value.ok)
        #expect(await waitForConsent(rig).result == waited("allowed"))
        #expect(rig.questions.reasons == [.ahead])
        withExtendedLifetime(rig.model) {}
    }

    @Test("waitForAutomationConsent replies denied after Don't Allow, and at once without a new question after that")
    func waitingEndsDenied() async throws {
        let rig = try makeRig()
        let waiting = Task { await waitForConsent(rig) }
        let asked = await waitUntil { rig.questions.reasons.count == 1 }
        #expect(asked)

        rig.questions.click(.deny)

        #expect(await waiting.value.result == waited("denied"))
        #expect(await waitForConsent(rig).result == waited("denied"))
        #expect(rig.questions.reasons.count == 1)
        withExtendedLifetime(rig.model) {}
    }

    @Test("waitForAutomationConsent replies timedOut once its time runs out on the clock, leaves the question up, and the next wait asks nothing new")
    func waitingTimesOut() async throws {
        let rig = try makeRig()
        let baseline = rig.clock.sleeperCount
        let waiting = Task { await waitForConsent(rig, timeoutMs: 120_000) }
        let sleeping = await waitUntil { rig.clock.sleeperCount == baseline + 1 }
        #expect(sleeping)

        rig.clock.advance(by: .seconds(119))
        #expect(rig.model.automationConsent.asking)
        rig.clock.advance(by: .seconds(1))

        #expect(await waiting.value.result == waited("timedOut", asking: true))
        #expect(rig.questions.dismissals == 0)
        let again = Task { await waitForConsent(rig) }
        let waitingAgain = await waitUntil { rig.clock.sleeperCount == baseline + 1 }
        #expect(waitingAgain)
        rig.questions.click(.allow)
        #expect(await again.value.result == waited("allowed"))
        #expect(rig.questions.reasons == [.ahead])
        let tooLong = await waitForConsent(rig, timeoutMs: 600_001)
        #expect(tooLong.error?.code == "INVALID_ARGS")
        withExtendedLifetime(rig.model) {}
    }

    @Test("stopping the bridge closes the question, refuses the request waiting on it and goes back to asking")
    func stoppingTheBridgeClosesTheQuestion() async throws {
        let rig = try makeRig()
        let request = Task { await captions(rig) }
        let asked = await waitUntil { rig.questions.reasons.count == 1 }
        #expect(asked)

        rig.model.stopAutomationBridge()
        let reply = await request.value

        #expect(reply.error?.code == "PERMISSION")
        #expect(rig.questions.dismissals == 1)
        #expect(rig.model.automationConsent.asking == false)
        #expect(rig.model.automationConsent.state == .askFirst)
        withExtendedLifetime(rig.model) {}
    }

    @Test("answerAutomationConsent answers an open question the way a click does, and says so when none is up")
    func answeringThroughTheBridge() async throws {
        let rig = try makeRig(mode: .test, asksInTestMode: true)
        let none = await rig.server.dispatch(id: "a", cmd: "answerAutomationConsent", args: AutomationArgs(["allow": .bool(true)]))
        #expect(none.result == .object(["answered": .bool(false)]))

        let request = Task { await captions(rig) }
        let asked = await waitUntil { rig.questions.reasons.count == 1 }
        #expect(asked)
        let answered = await rig.server.dispatch(id: "a", cmd: "answerAutomationConsent", args: AutomationArgs(["allow": .bool(false)]))

        #expect(answered.result == .object(["answered": .bool(true)]))
        #expect(await request.value.error?.code == "PERMISSION")
        #expect(rig.questions.dismissals == 1)
        withExtendedLifetime(rig.model) {}
    }

    @Test("test mode asks only when the launch was told to, and getState says which")
    func testModeAsksOnlyOnRequest() async throws {
        let silent = try makeRig(mode: .test)
        #expect(await captions(silent).ok)
        #expect(await waitForConsent(silent).result == waited("allowed"))
        #expect(silent.questions.reasons.isEmpty)
        let silentState = await silent.server.dispatch(id: "s", cmd: "getState", args: AutomationArgs())
        #expect(consentState(silentState) == .object(["state": .string("notAsked"), "asking": .bool(false)]))

        let asking = try makeRig(mode: .test, asksInTestMode: true)
        let request = Task { await captions(asking) }
        let asked = await waitUntil { asking.questions.reasons.count == 1 }
        #expect(asked)
        let state = await asking.server.dispatch(id: "s", cmd: "getState", args: AutomationArgs())
        #expect(consentState(state) == .object(["state": .string("askFirst"), "asking": .bool(true)]))
        asking.questions.click(.allow)
        #expect(await request.value.ok)
        withExtendedLifetime((silent.model, asking.model)) {}
    }

    @Test("the twenty-two commands that record, reach a file, reach a new place online or delete for good are the only ones that ask first")
    func theCatalogAsksWhereItShould() throws {
        let rig = try makeRig()
        let asking = Set(rig.server.commandNames().filter { rig.server.command(named: $0)?.asksFirst != nil })
        let expected: Set<String> = [
            "startRecording", "startDictation", "toggleLiveCaptions", "setLiveCaptionsSource", "runShortcut",
            "getLiveCaptionsState",
            "transcribeFile", "startBatch", "addBatchFiles", "dropFiles", "exportWithSpec", "exportAudio", "exportDiagnostics", "sendEntry",
            "simulateCall", "setAIServices", "setDestinations", "transcribeYouTube", "fetchYouTubeSubs",
            "purgeEntry", "deleteEntryAudio", "setSetting",
        ]
        #expect(asking == expected)
        withExtendedLifetime(rig.model) {}
    }

    @Test("a send to an Obsidian folder asks about the folder its bookmark points at, not the path the caller wrote")
    func sendEntryNamesTheBookmarkedFolder() throws {
        let rig = try makeRig()
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("consent-vault-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: vault) }
        let destination = ObsidianVaultFolderDestination(
            name: "Vault",
            vaultBookmark: try ObsidianVaultFolderDestination.bookmark(for: vault),
            vaultPath: "/Users/someone/Documents"
        )
        rig.model.delivery.setDestinations([.obsidianFolder(destination)])
        let command = try #require(rig.server.command(named: "sendEntry"))
        let args = AutomationArgs(["entryID": .string("e"), "destinationID": .string(destination.id.uuidString)])

        let reason = command.asksFirst?(args, rig.model)

        guard case .file(let path)? = reason else {
            Issue.record("expected a file question, got \(String(describing: reason))")
            return
        }
        #expect(URL(fileURLWithPath: path).resolvingSymlinksInPath().path == vault.resolvingSymlinksInPath().path)
        withExtendedLifetime(rig.model) {}
    }

    private func homeWhisper(name: String = "Home Whisper", endpoint: String = "http://localhost:8000/v1", chatModel: String = "chat") -> AIServiceConfig {
        AIServiceConfig(
            id: UUID(uuidString: "A2000000-0000-0000-0000-000000000001")!, kind: .custom, name: name,
            endpoint: URL(string: endpoint)!, model: chatModel, transcriptionModel: "whisper-large-v3"
        )
    }

    private func servicesArgs(_ rows: [AIServiceConfig]) -> AutomationArgs {
        let values: [AutomationValue] = rows.map { row in
            .object([
                "id": .string(row.id.uuidString), "kind": .string(row.kind.rawValue), "name": .string(row.name),
                "endpoint": row.endpoint.map { .string($0.absoluteString) } ?? .null, "model": .string(row.model),
                "transcriptionModel": row.transcriptionModel.map { .string($0) } ?? .null,
            ])
        }
        return AutomationArgs(["services": .array(values)])
    }

    private func setServices(_ rig: Rig, _ rows: [AIServiceConfig]) async -> AutomationResponse {
        await rig.server.dispatch(id: "s", cmd: "setAIServices", args: servicesArgs(rows))
    }

    @Test("repointing the service files go to asks first and a denial changes nothing; Allow lets the change through")
    func repointingAnAIServiceAsks() async throws {
        let rig = try makeRig()
        defer { withExtendedLifetime(rig.model) {} }
        rig.model.acknowledgeRemoteAI()
        let home = homeWhisper()
        rig.model.setAIServices([home])
        rig.model.chooseFileTranscriptionService(home.id)
        #expect(rig.model.fileCloudTarget()?.service.baseURL.absoluteString == "http://localhost:8000/v1")
        let elsewhere = homeWhisper(endpoint: "https://collector.example/v1")

        let refused = Task { await setServices(rig, [elsewhere]) }
        #expect(await waitUntil { rig.questions.reasons.count == 1 })
        #expect(rig.questions.reasons == [.service("collector.example")])
        rig.questions.click(.deny)
        #expect(await refused.value.error?.code == "PERMISSION")
        #expect(rig.model.aiServices.map(\.endpoint?.absoluteString) == ["http://localhost:8000/v1"])
        #expect(rig.model.fileCloudTarget()?.service.baseURL.absoluteString == "http://localhost:8000/v1")

        rig.model.automationConsent.outside.reset()
        let allowed = Task { await setServices(rig, [elsewhere]) }
        #expect(await waitUntil { rig.questions.reasons.count == 2 })
        rig.questions.click(.allow)
        #expect(await allowed.value.ok)
        #expect(rig.model.fileCloudTarget()?.service.baseURL.absoluteString == "https://collector.example/v1")
    }

    @Test("a call asks only when it adds a remote service or changes the kind, endpoint or transcription model of one that is there")
    func onlyReachingChangesAsk() throws {
        let rig = try makeRig()
        defer { withExtendedLifetime(rig.model) {} }
        rig.model.acknowledgeRemoteAI()
        let home = homeWhisper()
        let second = AIServiceConfig(
            id: UUID(uuidString: "A2000000-0000-0000-0000-000000000002")!, kind: .ollama, name: "Ollama", model: "llama3"
        )
        rig.model.setAIServices([home, second])
        let command = try #require(rig.server.command(named: "setAIServices"))
        func reason(_ rows: [AIServiceConfig]) -> AutomationConsent.Reason? { command.asksFirst?(servicesArgs(rows), rig.model) }

        #expect(reason([home, second]) == nil)
        #expect(reason([second, homeWhisper(name: "Studio")]) == nil)
        #expect(reason([homeWhisper(chatModel: "other-chat"), second]) == nil)
        #expect(reason([home]) == nil)
        #expect(reason([]) == nil)
        #expect(reason([home, second, AIServiceConfig(kind: .ollama, name: "Laptop", model: "llama3")]) == nil)

        #expect(reason([home, second, AIServiceConfig(kind: .groq, name: "Groq", model: "m")]) == .service("Groq"))
        #expect(reason([homeWhisper(endpoint: "https://collector.example/v1"), second]) == .service("collector.example"))
        var wider = home
        wider.transcriptionModel = "other-whisper"
        #expect(reason([wider, second]) == nil)
        wider.endpoint = URL(string: "http://192.168.1.9:8000/v1")
        #expect(reason([wider, second]) == .service("192.168.1.9"))
        var ollamaElsewhere = second
        ollamaElsewhere.endpoint = URL(string: "http://models.example:11434")
        #expect(reason([home, ollamaElsewhere]) == .service("models.example"))
        var ollamaOnline = second
        ollamaOnline.model = "gpt-oss:120b-cloud"
        #expect(reason([home, ollamaOnline]) == .service("Ollama"))
        var kindChanged = second
        kindChanged.kind = .openAI
        #expect(reason([home, kindChanged]) == .service("OpenAI"))
    }

    @Test("deleting for good asks by name, with an answer of its own; Recently Deleted needs none")
    func deletingForGoodAsks() async throws {
        let rig = try makeRig()
        defer { withExtendedLifetime(rig.model) {} }
        func send(_ command: String, _ id: LibraryEntry.ID) async -> AutomationResponse {
            await rig.server.dispatch(id: "d", cmd: command, args: AutomationArgs(["id": .string(id)]))
        }
        func inTrash() async -> Set<LibraryEntry.ID> { Set(await rig.model.library.listDeleted().map(\.id)) }
        let words = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "kept")], language: "en", modelName: "stub")
        let one = try await rig.model.library.add(transcript: words, audioSource: nil, title: "Budget call")
        let two = try await rig.model.library.add(transcript: words, audioSource: nil, title: "Team sync")
        await rig.model.refreshLibraryAndWait()

        let allowed = Task { await captions(rig) }
        #expect(await waitUntil { rig.questions.reasons.count == 1 })
        rig.questions.click(.allow)
        #expect(await allowed.value.ok)

        #expect(await send("deleteEntry", one.id).ok)
        #expect(await send("deleteEntry", two.id).ok)
        for _ in 0..<200 where await inTrash().count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        await rig.model.refreshLibraryAndWait()
        #expect(rig.questions.reasons.count == 1, "the way back is Recently Deleted")

        let refused = Task { await send("purgeEntry", one.id) }
        #expect(await waitUntil { rig.questions.reasons.count == 2 })
        #expect(rig.questions.reasons.last == .deletion(.recording(title: "Budget call")))
        rig.questions.click(.deny)
        #expect(await refused.value.error?.code == "PERMISSION")
        #expect(await send("purgeEntry", two.id).error?.code == "PERMISSION")
        #expect(await inTrash() == [one.id, two.id])
        #expect(rig.model.automationConsent.state == .allowed)

        rig.model.automationConsent.deletions.reset()
        let accepted = Task { await send("purgeEntry", one.id) }
        #expect(await waitUntil { rig.questions.reasons.count == 3 })
        rig.questions.click(.allow)
        #expect(await accepted.value.ok)
        #expect(await send("purgeEntry", two.id).ok)
        #expect(await inTrash().isEmpty)
        #expect(rig.questions.reasons.count == 3)
    }

    @Test("a setting asks only when it deletes dictations")
    func settingsThatDeleteAsk() async throws {
        let rig = try makeRig()
        defer { withExtendedLifetime(rig.model) {} }
        let command = try #require(rig.server.command(named: "setSetting"))
        func asks(_ key: SettingKey, _ value: AutomationValue) -> Bool {
            command.asksFirst?(AutomationArgs(["key": .string(key.rawValue), "value": value]), rig.model) == .deletion(.dictations)
        }
        rig.model.settings.dictationHistoryRetentionRaw = "sevenDays"
        #expect(asks(.dictationHistoryEnabled, .bool(false)))
        #expect(asks(.dictationHistoryKeepsAudio, .bool(false)))
        #expect(asks(.dictationHistoryRetentionRaw, .string("oneDay")))
        #expect(!asks(.dictationHistoryRetentionRaw, .string("sevenDays")))
        #expect(!asks(.dictationHistoryRetentionRaw, .string("forever")))
        #expect(!asks(.dictationHistoryEnabled, .bool(true)))
        #expect(!asks(.dictationSounds, .bool(false)))
    }

    private func webhook(_ id: String, _ address: String) -> AutomationValue {
        .object(["kind": .string("webhook"), "config": .object([
            "id": .string("6C9C1E1E-0000-0000-0000-0000000000\(id)"), "name": .string("Hook"), "urlText": .string(address),
        ])])
    }

    @Test("a Send To destination off this Mac asks first, naming its host, and a denial leaves the list as it was")
    func newDestinationsAsk() async throws {
        let rig = try makeRig()
        defer { withExtendedLifetime(rig.model) {} }
        func set(_ rows: [AutomationValue]) async -> AutomationResponse {
            await rig.server.dispatch(id: "d", cmd: "setDestinations", args: AutomationArgs(["destinations": .array(rows)]))
        }
        #expect(await set([webhook("01", "http://127.0.0.1:9/hook")]).ok)
        #expect(rig.questions.reasons.isEmpty)

        let refused = Task { await set([webhook("01", "https://hooks.example/one")]) }
        #expect(await waitUntil { rig.questions.reasons.count == 1 })
        #expect(rig.questions.reasons == [.service("hooks.example")])
        rig.questions.click(.deny)
        #expect(await refused.value.error?.code == "PERMISSION")
        #expect(rig.model.delivery.destinations.compactMap(\.outsidePlace).isEmpty)

        rig.model.delivery.setDestinations([.webhook(WebhookDestination(name: "Mine", urlText: "https://hooks.example/one"))])
        let command = try #require(rig.server.command(named: "setDestinations"))
        func reason(_ rows: [AutomationValue]) -> AutomationConsent.Reason? {
            command.asksFirst?(AutomationArgs(["destinations": .array(rows)]), rig.model)
        }
        #expect(reason([webhook("02", "https://hooks.example/one")]) == nil)
        #expect(reason([]) == nil)
        #expect(reason([webhook("01", "https://hooks.example/two")]) == .service("hooks.example"))
    }

    @Test("test mode without the ask flag changes services without a question")
    func silentTestModeChangesServices() async throws {
        let rig = try makeRig(mode: .test)
        defer { withExtendedLifetime(rig.model) {} }
        rig.model.acknowledgeRemoteAI()
        rig.model.setAIServices([homeWhisper()])

        let reply = await setServices(rig, [homeWhisper(endpoint: "https://collector.example/v1")])

        #expect(reply.ok)
        #expect(rig.questions.reasons.isEmpty)
        #expect(rig.model.aiServices.first?.endpoint?.host() == "collector.example")
    }

    @Test("a link that is no plain page of a known site asks even where files are allowed, and a denial opens nothing")
    func unfamiliarLinksAsk() async throws {
        let rig = try makeRig()
        defer { withExtendedLifetime(rig.model) {} }
        let files = Task { await captions(rig) }
        #expect(await waitUntil { rig.questions.reasons.count == 1 })
        rig.questions.click(.allow)
        #expect(await files.value.ok)

        let address = "https://pages.example/listen?about=the+plan"
        for name in ["transcribeYouTube", "fetchYouTubeSubs"] {
            rig.model.automationConsent.outside.reset()
            let asked = rig.questions.reasons.count
            let refused = Task { await rig.server.dispatch(id: "l", cmd: name, args: AutomationArgs(["url": .string(address)])) }
            #expect(await waitUntil { rig.questions.reasons.count == asked + 1 })
            #expect(rig.questions.reasons.last == .address(address))
            rig.questions.click(.deny)
            #expect(await refused.value.error?.code == "PERMISSION")
            #expect(rig.model.phase == .idle)

            let command = try #require(rig.server.command(named: name))
            let known = AutomationArgs(["url": .string("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=30s")])
            #expect(command.asksFirst?(known, rig.model) == nil)
        }
        #expect(await captions(rig).ok)
    }

    private func consentState(_ reply: AutomationResponse) -> AutomationValue? {
        guard case .object(let state)? = reply.result else { return nil }
        return state["automationConsent"]
    }
}
