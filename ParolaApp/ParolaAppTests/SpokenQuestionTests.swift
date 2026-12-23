import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

private typealias Feed = AsyncThrowingStream<String, Error>

/// Streams what the test feeds it, one feed per question.
private actor FedModel: LanguageModel {
    private var feeds: [Feed]
    init(_ feeds: [Feed]) { self.feeds = feeds }
    func respond(history: [ChatTurn]) async throws -> String { "" }
    private func next() -> Feed { feeds.removeFirst() }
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
    var choices: [LanguageModelTask: LanguageModelProviderChoice] = [:]
    private(set) var built: [LanguageModelTask] = []
    private let model: FedModel

    var question: SpokenQuestionController { dictationController.question }

    init(_ feeds: [Feed] = [], selected: String) {
        model = FedModel(feeds)
        dictationController.speak = { _, _ in }
        question.readSelection = { _ in .text(selected) }
        question.activate = {}
        question.connect(to: self)
    }

    func copyDictationText(_ text: String) {}
    func openAskLibrary(_ scope: AskLibraryModel.ScopeChoice?) {}
    func bringMainWindowForward(activate: () -> Void) {}
    func refreshAIAvailability() {}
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
    @Test("a question types nothing and leaves no dictation; only Insert puts its answer in", .timeLimit(.minutes(1)))
    func onlyInsertTypes() async throws {
        try await withOnDeviceMock(MockLanguageModelResponse(text: "Ten thousand.")) {
            let typed = CapturedInsertionStore()
            let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("spoken-question"))
            model.secureInputIsOn = { false }
            model.settings.dictationHistoryEnabled = true
            let controller = model.dictationController
            controller.speak = { _, _ in }
            controller.targetReader = { _ in DictationTarget(processID: 1, bundleID: "com.example.Notes", appName: "Notes") }
            controller.question.readSelection = { _ in .text("The budget is ten thousand.") }
            controller.recorderFactory = { _ in SayingRecorder(words: "what is the budget") }
            controller.inserterFactory = { CapturingTextInserter(store: typed) }

            model.startDictationFromIntent(.question)
            await waitUntil { controller.state == .listening }
            #expect(controller.takeAsks)
            model.stopDictationFromIntent()
            await waitUntil { controller.question.card?.ending != nil && controller.state == .idle }
            #expect(controller.question.card?.ending == .answered("Ten thousand."))
            #expect(controller.beat == nil)
            #expect(typed.all().isEmpty)
            #expect(model.dictationHistory.records.isEmpty)

            controller.question.insert()
            await waitUntil { controller.beat == .inserted }
            #expect(typed.all() == ["Ten thousand."])
            #expect(!controller.question.isUp)
            #expect(model.dictationHistory.records.isEmpty)
            model.abortDictation()
        }
    }

    @Test("a question ended or replaced writes nothing later", .timeLimit(.minutes(1)), arguments: [true, false])
    func endedQuestionWritesNothing(isReplaced: Bool) async throws {
        let (first, firstFeed) = Feed.makeStream()
        let (second, secondFeed) = Feed.makeStream()
        let host = Host([first, second], selected: "The budget is ten thousand.")
        let question = host.question
        let target = DictationTarget(processID: 1)

        question.heard("What is the budget?", in: target)
        let late = try #require(question.run)
        firstFeed.yield("Ten")
        await waitUntil { question.words == "Ten" }
        if isReplaced { question.heard("Is it final?", in: target) } else { question.end() }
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
            #expect(question.card?.ending == nil)
        }
        #expect(host.askLibrary.turns.count == (isReplaced ? 2 : 1))
    }

    @Test("a dictation that starts takes the pill, and the answer lands in Ask Library", .timeLimit(.minutes(1)))
    func dictationTakesThePill() async throws {
        let (feed, words) = Feed.makeStream()
        let host = Host([feed], selected: "The budget is ten thousand.")
        let controller = host.dictationController

        host.question.heard("What is the budget?", in: DictationTarget(processID: 1))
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

    @Test("selected text goes only to the clean-up's model, and its answer to no other service after", .timeLimit(.minutes(1)))
    func selectedTextGoesToItsOwnModel() async {
        let cloud = LanguageModelProviderChoice.cloud(provider: .openAI, model: "any")
        let (feed, words) = Feed.makeStream()
        let host = Host([feed], selected: "Our plan for spring.")
        host.choices[.libraryQuestions] = cloud
        host.question.heard("What is this?", in: DictationTarget(processID: 1))
        words.yield("A plan.")
        words.finish()
        await host.question.run?.value
        #expect(host.built == [.dictationCleanup])
        #expect(host.question.card?.ending == .answered("A plan."))
        #expect(!AskLibraryModel.remembers(answerOf: .onDevice, askedNext: cloud))
        #expect(AskLibraryModel.remembers(answerOf: cloud, askedNext: cloud))
        #expect(AskLibraryModel.remembers(answerOf: cloud, askedNext: .onDevice))

        let password = Host(selected: "a password")
        password.question.heard("What is this?", in: DictationTarget(processID: 1, isSecure: true))
        await password.question.run?.value
        #expect(password.built.isEmpty)

        let off = Host(selected: "Our plan for spring.")
        off.aiUnavailableReason = "Apple Intelligence is off."
        off.question.heard("What is this?", in: DictationTarget(processID: 1))
        await off.question.run?.value
        #expect(off.built.isEmpty)
        #expect(off.question.card?.ending == .failed("Apple Intelligence is off.", canTryAgain: true))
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
