import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

private typealias Feed = AsyncThrowingStream<String, Error>

/// Streams what the test feeds it, one feed per question.
private actor FedModel: LanguageModel {
    private var feeds: [Feed]
    private(set) var asked = 0
    init(_ feeds: [Feed]) { self.feeds = feeds }
    func respond(history: [ChatTurn]) async throws -> String { "" }
    private func next() -> Feed {
        asked += 1
        return feeds.removeFirst()
    }
    nonisolated func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    for try await piece in await self.next() { continuation.yield(piece) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}

@MainActor
private final class Host: SpokenQuestionHost {
    let dictationController = DictationController()
    let askLibrary = AskLibraryModel()
    var openSceneWindowAction: ((String) -> Void)?
    var aiUnavailableReason: String?
    var allowsRemoteAIServices = true
    var aiServicesRevision = 0
    var quitPending = false
    var choices: [LanguageModelTask: LanguageModelProviderChoice] = [:]
    private(set) var built: [LanguageModelTask] = []
    let model: FedModel

    var question: SpokenQuestionController { dictationController.question }

    init(_ feeds: [Feed] = [], selected: String) {
        model = FedModel(feeds)
        dictationController.speak = { _, _ in }
        question.readSelection = { _ in .text(selected) }
        question.selectionNow = { AXSelection.none }
        question.activate = {}
        question.connect(to: self)
    }

    /// The end of a question's take, as the coordinator runs it.
    func ask(_ words: String, in target: DictationTarget = DictationTarget(processID: 1)) async {
        await handover(in: target).words(words)
    }

    func handover(in target: DictationTarget = DictationTarget(processID: 1)) -> DictationHandover {
        let configuration = question.takeConfiguration(
            DictationPipelineConfiguration(postProcessor: DictationNoProcessing()), words: FindReplacePostProcessor(rules: [])
        )
        return configuration.handover?(target) ?? DictationHandover(words: { _ in }, missed: { _, _ in })
    }

    private(set) var copied: [String] = []
    func copyDictationText(_ text: String) { copied.append(text) }
    var hiddenOnline: PersonalDataRules? { nil }
    func outgoingAnswer(_ answer: String) async -> String { answer.replacingOccurrences(of: "Giulia", with: "[NAME 1]") }
    func openAskLibrary(_ scope: AskLibraryModel.ScopeChoice?) {}
    func bringMainWindowForward(activate: () -> Void) {}
    func refreshAIAvailability() -> Task<Void, Never>? { nil }
    func isAIAvailable(for task: LanguageModelTask) -> Bool { aiUnavailableReason == nil }
    func resolvedLanguageModelChoice(for task: LanguageModelTask) -> LanguageModelProviderChoice { choices[task] ?? .onDevice }
    func tokenBudget(for task: LanguageModelTask) -> TokenBudget { TokenBudget(tokens: 4_000) }
    func makeLanguageModel(for task: LanguageModelTask, instructions: String?) async throws -> any LanguageModel {
        built.append(task)
        return model
    }
}

private struct SayingRecorder: DictationRecorder {
    let words: String
    func start() async throws {}
    func stopAndTranscribe() async throws -> String { words }
}

@MainActor
@Suite("Questions asked by voice", .serialized)
struct SpokenQuestionTests {
    @Test("a question types nothing and leaves no dictation, and Insert goes over a selection only once it says so", .timeLimit(.minutes(1)))
    func onlyInsertTypes() async throws {
        try await withOnDeviceMock(MockLanguageModelResponse(text: "Ten thousand.")) {
            let typed = CapturedInsertionStore()
            let selected = OSAllocatedUnfairLock(initialState: AXSelection.none)
            let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("spoken-question"))
            model.secureInputIsOn = { false }
            model.settings.dictationHistoryEnabled = true
            let controller = model.dictationController
            let question = controller.question
            controller.speak = { _, _ in }
            controller.targetReader = { _ in DictationTarget(processID: 1, bundleID: "com.example.Notes", appName: "Notes") }
            question.readSelection = { _ in .text("The budget is ten thousand.") }
            question.selectionNow = { selected.withLock { $0 } }
            controller.recorderFactory = { _ in SayingRecorder(words: "what is the budget") }
            controller.inserterFactory = { CapturingTextInserter(store: typed) }

            model.startDictationFromIntent(.question)
            await waitUntil { controller.state == .listening }
            #expect(controller.takeAsks)
            model.stopDictationFromIntent()
            await waitUntil { question.card?.ending != nil && controller.state == .idle && !question.replaces }
            #expect(question.card?.ending == .answered("Ten thousand."))
            #expect(controller.beat == nil)
            #expect(typed.all().isEmpty)
            #expect(model.dictationHistory.records.isEmpty)

            selected.withLock { $0 = .text("words selected since") }
            question.insert()
            await question.inserting?.value
            #expect(question.replaces)
            #expect(typed.all().isEmpty)

            question.insert()
            await question.inserting?.value
            #expect(typed.all() == ["Ten thousand."])
            #expect(!question.isUp)
            #expect(model.dictationHistory.records.isEmpty)
            model.abortDictation()
        }
    }

    @Test("an answer about text another app has selected goes back as it came, whatever is hidden in what the library says", .timeLimit(.minutes(1)))
    func selectionAnswersStayWhole() async throws {
        let (feed, words) = Feed.makeStream()
        let host = Host([feed], selected: "Giulia keeps the budget.")
        await host.ask("Who keeps it?")
        words.yield("Giulia does.")
        words.finish()
        await host.question.run?.value
        host.question.copy()
        await waitUntil { !host.copied.isEmpty }
        #expect(host.copied == ["Giulia does."])
    }

    @Test("a question ended or replaced writes nothing later", .timeLimit(.minutes(1)), arguments: [true, false])
    func endedQuestionWritesNothing(isReplaced: Bool) async throws {
        let (first, firstFeed) = Feed.makeStream()
        let (second, secondFeed) = Feed.makeStream()
        let host = Host([first, second], selected: "The budget is ten thousand.")
        let question = host.question

        await host.ask("What is the budget?")
        let late = try #require(question.run)
        firstFeed.yield("Ten")
        await waitUntil { question.words == "Ten" }
        if isReplaced { await host.ask("Is it final?") } else { question.end() }
        firstFeed.yield(" thousand, and more")
        firstFeed.finish()
        await late.value
        #expect(host.askLibrary.turns.first?.answer?.text == "Ten")

        if isReplaced {
            secondFeed.yield("No.")
            secondFeed.finish()
            await question.run?.value
            #expect(question.card?.question == "Is it final?")
            #expect(question.card?.ending == .answered("No."))
        } else {
            #expect(!question.isUp)
            #expect(question.words == "Ten")
        }
        #expect(host.askLibrary.turns.count == (isReplaced ? 2 : 1))
    }

    @Test("a dictation that starts takes the pill, and the answer lands in Ask Library", .timeLimit(.minutes(1)))
    func dictationTakesThePill() async throws {
        let (feed, words) = Feed.makeStream()
        let host = Host([feed], selected: "The budget is ten thousand.")
        let controller = host.dictationController

        await host.ask("What is the budget?")
        let run = try #require(host.question.run)
        controller.handleStateChange(.listening, generation: controller.coordinatorGeneration)
        #expect(host.question.card == nil)
        words.yield("Ten thousand.")
        words.finish()
        await run.value
        #expect(host.question.card == nil)
        #expect(host.askLibrary.turns.first?.answer?.text == "Ten thousand.")
        controller.handleStateChange(.idle, generation: controller.coordinatorGeneration)
    }

    @Test("a question that loses the pill before it has an answer stays in Ask Library with why", .timeLimit(.minutes(1)))
    func lostQuestionsStay() async throws {
        let (first, silent) = Feed.makeStream()
        defer { silent.finish() }
        let (second, words) = Feed.makeStream()
        let host = Host([first, second], selected: "The budget is ten thousand.")
        await host.ask("What is the budget?")
        await waitUntil { await host.model.asked == 1 }
        await host.ask("Is it final?")
        words.yield("No.")
        words.finish()
        await host.question.run?.value
        #expect(host.askLibrary.turns.map(\.question) == ["What is the budget?", "Is it final?"])
        #expect(host.askLibrary.turns.first?.failure != nil)

        let off = Host(selected: "The budget is ten thousand.")
        off.aiUnavailableReason = "Apple Intelligence is off."
        await off.ask("What is the budget?")
        let run = try #require(off.question.run)
        let controller = off.dictationController
        controller.handleStateChange(.listening, generation: controller.coordinatorGeneration)
        await run.value
        #expect(off.askLibrary.turns.first?.failure?.message == "Apple Intelligence is off.")
        #expect(off.askLibrary.turns.count == 1)
        controller.handleStateChange(.idle, generation: controller.coordinatorGeneration)
    }

    @Test("the question is about what was selected as the key was let go", .timeLimit(.minutes(1)))
    func selectionIsReadAtTheRelease() async {
        let selected = OSAllocatedUnfairLock(initialState: "The first paragraph.")
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let (feed, words) = Feed.makeStream()
        let host = Host([feed], selected: "")
        host.question.readSelection = { _ in
            reads.withLock { $0 += 1 }
            return .text(selected.withLock { $0 })
        }
        let handover = host.handover()
        await waitUntil { reads.withLock { $0 } == 1 }
        selected.withLock { $0 = "Another paragraph." }
        words.yield("A plan.")
        words.finish()
        await handover.words("What is this?")
        await host.question.run?.value
        #expect(host.question.card?.selection == "The first paragraph.")
        #expect(reads.withLock { $0 } == 1)
    }

    @Test("selected text goes only to the clean-up's model, its answer to no other service after, and nothing goes once a quit began", .timeLimit(.minutes(1)))
    func selectedTextGoesToItsOwnModel() async {
        let cloud = LanguageModelProviderChoice.cloud(provider: .openAI, model: "any")
        let (feed, words) = Feed.makeStream()
        let host = Host([feed], selected: "Our plan for spring.")
        host.choices[.libraryQuestions] = cloud
        words.yield("A plan.")
        words.finish()
        await host.ask("What is this?")
        await host.question.run?.value
        #expect(host.built == [.dictationCleanup])
        #expect(host.question.card?.ending == .answered("A plan."))
        #expect(!AskLibraryModel.remembers(answerOf: .onDevice, askedNext: cloud))
        #expect(AskLibraryModel.remembers(answerOf: cloud, askedNext: cloud))
        #expect(AskLibraryModel.remembers(answerOf: cloud, askedNext: .onDevice))

        let password = Host(selected: "a password")
        await password.ask("What is this?", in: DictationTarget(processID: 1, isSecure: true))
        await password.question.run?.value
        #expect(password.built.isEmpty)

        let quitting = Host(selected: "Our plan for spring.")
        quitting.quitPending = true
        await quitting.ask("What is this?")
        await quitting.question.run?.value
        #expect(quitting.built.isEmpty)
        #expect(quitting.question.card == nil)
    }

    /// The store is process-global while suites run in parallel, so the lease keeps other suites out of its slots.
    private func withOnDeviceMock(_ response: MockLanguageModelResponse, _ body: @MainActor () async throws -> Void) async throws {
        try await MockLanguageModelStore.shared.withLease {
            await MockLanguageModelStore.shared.clear()
            await MockLanguageModelStore.shared.install(provider: .foundation, response: response)
            do {
                try await body()
            } catch {
                await MockLanguageModelStore.shared.clear()
                throw error
            }
            await MockLanguageModelStore.shared.clear()
        }
    }
}
