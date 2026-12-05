import Foundation
import Testing
@testable import ParolaCore
@testable import ParolaDictation

@Suite("Learning from fixes")
struct FixLearningTests {
    private func learned(_ inserted: String, _ edited: String, typingOn: Bool = false) -> LearnedPair? {
        FixLearning.learnedPair(inserted: inserted, edited: edited, typingOnAllowed: typingOn)
    }

    @Test("one misheard word replaced by a similar one is learned")
    func oneWordChanged() {
        #expect(learned("we deploy on cubernetes tomorrow", "we deploy on Kubernetes tomorrow") == LearnedPair(heard: "cubernetes", written: "Kubernetes"))
        #expect(learned("send it to Giulia.", "send it to Julia.") == LearnedPair(heard: "Giulia", written: "Julia"))
    }

    @Test("a two-word name, or two words heard for one, is learned")
    func twoWordName() {
        #expect(learned("lunch with jon smyth today", "lunch with John Smith today") == LearnedPair(heard: "jon smyth", written: "John Smith"))
        #expect(learned("the cooper netties cluster", "the Kubernetes cluster") == LearnedPair(heard: "cooper netties", written: "Kubernetes"))
    }

    @Test("a change of case, a deletion, a rewrite or several changes far apart teach nothing")
    func notLearned() {
        #expect(learned("meet at the cafe", "meet at the Cafe") == nil)
        #expect(learned("meet at the cafe today", "meet at the today") == nil)
        #expect(learned("meet at the cafe", "let's skip lunch entirely") == nil)
        #expect(learned("cubernetes runs the cluster for jon", "Kubernetes runs the cluster for John") == nil)
        #expect(learned("the cat sat", "the dog sat") == nil)
        #expect(learned("meet at the cafe", "meet at the cafe") == nil)
    }

    @Test("words typed on after the end are allowed only when nothing followed the dictation")
    func typingOn() {
        #expect(learned("ask cubernetes", "ask Kubernetes and more", typingOn: true) == LearnedPair(heard: "cubernetes", written: "Kubernetes"))
        #expect(learned("ask cubernetes", "ask Kubernetes and more", typingOn: false) == nil)
    }

    @Test("similar shape: close spelling or sound passes, a different word doesn't")
    func similarShape() {
        #expect(FixLearning.isSimilarShape("parola", "Parolla"))
        #expect(FixLearning.isSimilarShape("cooper netties", "Kubernetes"))
        #expect(FixLearning.isSimilarShape("perche", "perché"))
        #expect(!FixLearning.isSimilarShape("hello", "goodbye"))
        #expect(!FixLearning.isSimilarShape("in", "on"))
        #expect(!FixLearning.isSimilarShape("two", "2"))
    }

    @Test("a swap between real words teaches nothing; a misspelling or a name does")
    func onlyMisspellingsOrNames() throws {
        let dictionary: Set<String> = ["their", "there", "kate", "cate", "ask", "now", "meet", "jon"]
        let knows: (String) -> Bool = { dictionary.contains($0.lowercased()) }
        let swap = try #require(learned("put it over their now", "put it over there now"))
        #expect(!FixLearning.isWorthLearning(swap, isKnownWord: knows))
        let misspelled = try #require(learned("ask cubernetes now", "ask kubernetes now"))
        #expect(FixLearning.isWorthLearning(misspelled, isKnownWord: knows))
        let name = try #require(learned("meet cate now", "meet Kate now"))
        #expect(name.writtenLooksLikeName)
        #expect(FixLearning.isWorthLearning(name, isKnownWord: knows))
        let twoWordName = try #require(FixLearning.learnedPair(inserted: "jon smyth", edited: "John Smith", typingOnAllowed: false, textBefore: "Hi. "))
        #expect(FixLearning.isWorthLearning(twoWordName, isKnownWord: knows))
        let sentenceStart = try #require(FixLearning.learnedPair(inserted: "cate came", edited: "Kate came", typingOnAllowed: false, textBefore: "Done. "))
        #expect(!sentenceStart.writtenLooksLikeName)
        #expect(!FixLearning.isWorthLearning(sentenceStart, isKnownWord: knows))
    }

    @Test("a pair turned down, or a word the list already has, is never added again")
    func rejectedAndDuplicates() throws {
        let pair = LearnedPair(heard: "cubernetes", written: "Kubernetes")
        let entry = try #require(FixLearning.entry(for: pair, in: [], rejected: []))
        #expect(entry.find == "cubernetes" && entry.replace == "Kubernetes")
        #expect(entry.source == .learned && entry.appliesTo == .dictation && entry.enabled && entry.wholeWord)
        #expect(FixLearning.entry(for: pair, in: [entry], rejected: []) == nil)
        #expect(FixLearning.entry(for: pair, in: [], rejected: [LearnedPair(heard: "Cubernetes", written: "kubernetes").key]) == nil)
    }

    @Test("the anchor finds the dictation at the caret and the region between its neighbours")
    func anchorAndRegion() throws {
        let anchor = try #require(FixAnchor(value: "Hi, we deploy on cubernetes. Bye", caret: 28, inserted: "we deploy on cubernetes."))
        #expect(anchor.before == "Hi, " && anchor.after == " Bye")
        #expect(anchor.region(in: "Hi, we deploy on Kubernetes. Bye") == "we deploy on Kubernetes.")
        #expect(anchor.region(in: "Hello there") == nil)
        #expect(FixAnchor(value: "nothing here", caret: 3, inserted: "cubernetes") == nil)
    }

    @Test("a secure field gives nothing")
    func secureField() async {
        let field = ScriptedField([.secure, .text("Kubernetes", caret: nil)])
        #expect(await FixWatch(clock: StepClock()).run(inserted: "cubernetes", field: field) == nil)
    }

    @Test("the watch learns once the fix settles, and stops when focus leaves")
    func watchStopsOnFocusChange() async {
        let field = ScriptedField([
            .text("ask cubernetes now", caret: 14), .text("ask Kubernetes now", caret: 14), .left,
            .text("ask Kubernetes now", caret: 14),
        ])
        let pair = await FixWatch(clock: StepClock()).run(inserted: "ask cubernetes", field: field)
        #expect(pair == LearnedPair(heard: "cubernetes", written: "Kubernetes"))
        #expect(field.reads == 3)
    }

    @Test("a fix still being typed is learned only once it stays put")
    func watchWaitsForTheFixToSettle() async {
        let field = ScriptedField([
            .text("ask cubernetes now", caret: 14), .text("ask Kubernete now", caret: 13), .text("ask Kubernetes now", caret: 14),
            .text("ask Kubernetes now", caret: 14),
        ], repeatsLast: true)
        let pair = await FixWatch(clock: StepClock()).run(inserted: "ask cubernetes", field: field)
        #expect(pair == LearnedPair(heard: "cubernetes", written: "Kubernetes"))
        #expect(field.reads == 7)
    }

    @Test("the watch gives up at the time limit")
    func watchStopsAtLimit() async {
        let field = ScriptedField([.text("ask cubernetes", caret: 14)], repeatsLast: true)
        var watch = FixWatch(clock: StepClock())
        watch.limit = .seconds(60)
        #expect(await watch.run(inserted: "ask cubernetes", field: field) == nil)
        #expect(field.reads == 121)
    }
}

private final class ScriptedField: FixWatchField, @unchecked Sendable {
    // @unchecked is safe: `script` and `count` are only touched under `lock`.
    private let lock = NSLock()
    private var script: [FixFieldReading]
    private var count = 0
    private let repeatsLast: Bool

    init(_ script: [FixFieldReading], repeatsLast: Bool = false) {
        self.script = script
        self.repeatsLast = repeatsLast
    }

    var reads: Int { lock.withLock { count } }

    func read() async -> FixFieldReading {
        lock.withLock {
            count += 1
            guard !script.isEmpty else { return .left }
            return script.count == 1 && repeatsLast ? script[0] : script.removeFirst()
        }
    }
}

/// A clock whose sleeps pass at once and move it on by their length.
private final class StepClock: Clock, @unchecked Sendable {
    // @unchecked is safe: `current` is only touched under `lock`.
    private let lock = NSLock()
    private var current = ContinuousClock.Instant.now

    var now: ContinuousClock.Instant { lock.withLock { current } }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
        lock.withLock { current = max(current, deadline) }
    }
}
