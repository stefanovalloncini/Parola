import Foundation
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

private struct ImmediateClock: Clock {
    typealias Instant = ContinuousClock.Instant
    var now: Instant { ContinuousClock().now }
    var minimumResolution: Duration { .zero }
    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        try Task.checkCancellation()
        await Task.yield()
    }
}

@MainActor
@Suite("AppModel find & replace")
struct FindAndReplaceTests {
    let model: AppModel

    init() {
        model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("findreplace"))
        model.transcript = Self.makeTranscript()
    }

    static func makeTranscript(
        _ texts: [String] = ["Hello world.", "Hello again, world.", "Goodbye WORLD!"]
    ) -> Transcript {
        let segments = texts.enumerated().map { idx, text in
            TranscriptSegment(
                id: idx,
                start: Double(idx),
                end: Double(idx) + 1,
                text: text
            )
        }
        return Transcript(segments: segments, language: "en", modelName: "tiny")
    }

    private func openFind(query: String, caseSensitive: Bool = false) {
        model.find.isOpen = true
        model.find.caseSensitive = caseSensitive
        model.find.query = query
        model.find.rescanNow()
    }

    @Test("matches array reflects every occurrence with their segment IDs")
    func matchComputation() {
        openFind(query: "Hello")

        #expect(model.find.matches.count == 2)
        #expect(model.find.matches.map(\.segmentID) == [0, 1])
    }

    @Test("matches stay empty until find is opened")
    func matchesIgnoredWhenFindClosed() {
        model.find.query = "world"
        model.find.rescanNow()

        #expect(model.find.isOpen == false)
        #expect(model.find.matches.isEmpty)
    }

    @Test("editing the transcript recomputes matches")
    func transcriptChangeInvalidatesMatches() throws {
        openFind(query: "Hello")
        try #require(model.find.matches.count == 2)

        model.editSegment(id: 0, newText: "Howdy world.")
        model.find.rescanNow()

        #expect(model.find.matches.count == 1)
        #expect(model.find.matches.first?.segmentID == 1)
    }

    @Test("goToNextMatch advances and wraps")
    func nextMatchWraps() throws {
        openFind(query: "Hello")
        try #require(model.find.matches.count == 2)

        model.find.currentMatchIndex = 0
        model.find.next()
        #expect(model.find.currentMatchIndex == 1)
        model.find.next()
        #expect(model.find.currentMatchIndex == 0)
    }

    @Test("goToPreviousMatch steps back and wraps")
    func previousMatchWraps() throws {
        openFind(query: "Hello")
        try #require(model.find.matches.count == 2)

        model.find.currentMatchIndex = 0
        model.find.previous()
        #expect(model.find.currentMatchIndex == 1)
        model.find.previous()
        #expect(model.find.currentMatchIndex == 0)
    }

    @Test("navigation is a no-op when matches is empty")
    func navigationWithoutMatches() throws {
        openFind(query: "no-such-word")
        try #require(model.find.matches.isEmpty)

        model.find.currentMatchIndex = 0
        model.find.next()
        model.find.previous()
        #expect(model.find.currentMatchIndex == 0)
    }

    @Test("replaceAllMatches rewrites every occurrence and clears matches")
    func replaceAll() throws {
        openFind(query: "world")
        model.find.replacement = "earth"
        try #require(model.find.matches.count == 3)

        model.replaceAllMatches()

        let texts = model.transcript?.segments.map(\.text) ?? []
        #expect(texts == ["Hello earth.", "Hello again, earth.", "Goodbye earth!"])
        #expect(model.find.matches.isEmpty)
    }

    @Test("the Whole words toggle recomputes the matches")
    func wholeWordsRecomputes() async {
        model.transcript = Self.makeTranscript(["cat category cat.", "concat"])
        openFind(query: "cat")
        #expect(model.find.matches.count == 4)

        model.find.wholeWords = true
        #expect(await waitUntil { model.find.matches.count == 2 })
        model.find.wholeWords = false
        #expect(await waitUntil { model.find.matches.count == 4 })
    }

    @Test("Replace All with Whole words leaves embedded hits alone")
    func replaceAllWholeWords() {
        model.transcript = Self.makeTranscript(["cat category cat."])
        model.find.wholeWords = true
        openFind(query: "cat")
        model.find.replacement = "dog"
        model.replaceAllMatches()
        #expect(model.transcript?.segments.map(\.text) == ["dog category dog."])
    }

    @Test("revealInTranscript honours Whole words")
    func revealWholeWords() {
        model.transcript = Self.makeTranscript(["category"])
        model.find.wholeWords = true
        model.revealInTranscript("cat")
        #expect(!model.find.isOpen)
    }

    @Test("replaceCurrentMatch updates only the active segment")
    func replaceCurrent() throws {
        openFind(query: "Hello")
        model.find.replacement = "Hi"
        model.find.currentMatchIndex = 0
        try #require(model.find.matches.count == 2)

        model.replaceCurrentMatch()

        #expect(model.transcript?.segments[0].text == "Hi world.")
        #expect(model.transcript?.segments[1].text == "Hello again, world.")
        #expect(model.find.matches.count == 1)
    }

    @Test("a Replace scans once: the rescan its edit queued is dropped")
    func replaceScansOnce() throws {
        openFind(query: "Hello")
        model.find.replacement = "Hi"
        try #require(model.find.matches.count == 2)

        model.replaceCurrentMatch()
        #expect(model.find.debounce?.isCancelled ?? true)
        #expect(model.find.matches.count == 1)

        model.replaceAllMatches()
        #expect(model.find.debounce?.isCancelled ?? true)
        #expect(model.find.matches.isEmpty)
    }

    @Test("case-insensitive search catches more than case-sensitive")
    func caseSensitivity() {
        openFind(query: "world", caseSensitive: false)
        #expect(model.find.matches.count == 3)

        openFind(query: "world", caseSensitive: true)
        #expect(model.find.matches.count == 2)
    }

    @Test("a new query starts at its first match, and an edit under an open query leaves the selection where it is")
    func theMatchRule() throws {
        openFind(query: "Hello")
        #expect(model.currentSegmentID == 0)
        model.find.next()
        #expect(model.currentSegmentID == 1)

        model.editSegment(id: 2, newText: "Goodbye there!")
        model.find.rescanNow()
        #expect(model.find.currentMatchIndex == 1)
        #expect(model.currentSegmentID == 1)

        model.find.query = "world"
        model.find.rescanNow()
        #expect(model.find.currentMatchIndex == 0)
        #expect(model.currentSegmentID == 0)
    }

    @Test("toggleFind clears state on close")
    func toggleFindClearsState() throws {
        openFind(query: "world")
        try #require(model.find.matches.isEmpty == false)

        model.toggleFind()

        #expect(model.find.isOpen == false)
        #expect(model.find.query == "")
        #expect(model.find.matches.isEmpty)
        #expect(model.find.currentMatchIndex == 0)
    }

    @Test("Find… opens the bar once and asks for the query field every time")
    func beginFindAsksForTheQueryField() {
        let before = model.find.focusRequests

        model.beginFind()
        #expect(model.find.isOpen)
        #expect(model.find.focusRequests == before &+ 1)

        model.beginFind()
        #expect(model.find.isOpen)
        #expect(model.find.focusRequests == before &+ 2)
    }

    @Test("Find… in Summary shows the transcript and opens its bar there")
    func findInSummaryShowsTheTranscript() {
        model.transcriptPaneMode = .summary

        model.beginFind()

        #expect(model.transcriptPaneMode == .transcript)
        #expect(model.find.isOpen)
    }

    @Test("the media bar gets the main window's Find only while its bar shows, not behind Summary or Chat")
    func mediaBarFindFollowsTheBar() {
        openFind(query: "world")
        #expect(model.mediaBarFind === model.find)

        model.transcriptPaneMode = .summary
        #expect(model.mediaBarFind == nil)
        model.transcriptPaneMode = .chat
        #expect(model.mediaBarFind == nil)
    }

    @Test("Find… in Chat opens the chat's message filter, not the transcript's bar")
    func findInChatFiltersMessages() {
        model.transcriptPaneMode = .chat
        let before = model.chatSearchRequests

        model.beginFind()

        #expect(model.transcriptPaneMode == .chat)
        #expect(!model.find.isOpen)
        #expect(model.chatSearchRequests == before &+ 1)
    }

    @Test("a Find left open in the transcript can't step or replace while another pane shows")
    func findHiddenOutsideTheTranscript() {
        openFind(query: "world")
        #expect(model.keyWindowFindIsOpen)

        model.transcriptPaneMode = .summary
        #expect(!model.keyWindowFindIsOpen)
        #expect(!model.transcriptFindBarShows)

        model.transcriptPaneMode = .transcript
        #expect(model.transcriptFindBarShows)
    }

    @Test("every replacement asks the find bar for a fresh editing session")
    func replacementsAreCounted() {
        openFind(query: "world")
        model.find.replacement = "earth"
        let before = model.find.replacementCount

        model.replaceCurrentMatch()
        #expect(model.find.replacementCount == before &+ 1)

        model.replaceAllMatches()
        #expect(model.find.replacementCount == before &+ 2)
    }

    @Test("match(in:) groups matches by segment")
    func matchesPerSegment() {
        model.transcript = Self.makeTranscript(["abc abc", "abc"])
        openFind(query: "abc")

        #expect(model.find.matches(in: 0).count == 2)
        #expect(model.find.matches(in: 1).count == 1)
        #expect(model.find.matches(in: 99).isEmpty)
    }

    // MARK: - findWord

    private func makeDebouncedModel() -> AppModel {
        let bootstrap = AppBootstrap(
            mode: .test,
            library: makeTempLibraryURL("findword"),
            defaultsOverride: temporaryDefaults(),
            sideEffects: [],
            filePicker: TestFilePicker(),
            clock: ImmediateClock()
        )
        let model = AppModel(bootstrap: bootstrap)
        model.transcript = Self.makeTranscript()
        return model
    }

    private func waitForMatches(_ model: AppModel, on segmentIDs: [Int]) async -> Bool {
        for _ in 0..<3_000 {
            if model.find.matches.map(\.segmentID) == segmentIDs { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test("findWord opens Find and lands on the word's matches")
    func findWordOpensWithMatches() async {
        let model = makeDebouncedModel()

        model.findWord("world")

        #expect(model.find.isOpen)
        #expect(model.find.query == "world")
        #expect(await waitForMatches(model, on: [0, 1, 2]))
    }

    @Test("findWord replaces the query while Find is already open")
    func findWordReplacesOpenQuery() async {
        let model = makeDebouncedModel()
        model.findWord("Hello")
        _ = await waitForMatches(model, on: [0, 1])

        model.findWord("Goodbye")

        #expect(model.find.query == "Goodbye")
        #expect(await waitForMatches(model, on: [2]))
    }

    @Test("opening a search result opens Find on the query it matched")
    func revealOpensFindOnABodyHit() {
        model.revealInTranscript("world")
        #expect(model.find.isOpen)
        #expect(model.find.query == "world")
    }

    /// An entry can match on its title, summary or speaker names, none of which the transcript body holds.
    @Test("a match the transcript body does not hold leaves Find closed")
    func revealSkipsWhenTheBodyHasNoHit() {
        model.revealInTranscript("ornitorinco")
        #expect(!model.find.isOpen)
        #expect(model.find.query.isEmpty)
    }

    @Test("opening a result with no transcript loaded leaves Find closed")
    func revealSkipsWithoutATranscript() {
        model.transcript = nil
        model.revealInTranscript("world", at: .init(seconds: 2, segmentIndex: 2, textOffset: 30))
        #expect(!model.find.isOpen)
        #expect(model.currentSegmentID == nil)
    }

    @Test("a result with a known position selects that segment")
    func revealSelectsTheHitsSegment() {
        model.revealInTranscript("world", at: .init(seconds: 2, segmentIndex: 2, textOffset: 30))
        #expect(model.currentSegmentID == 2)
        #expect(model.find.isOpen)
        #expect(model.find.query == "world")
    }

    /// The index matches without regard to case, so its position stands where Find would show nothing.
    @Test("a case-sensitive Find selects the segment and stays closed")
    func revealSelectsTheSegmentUnderCaseSensitiveFind() {
        model.find.caseSensitive = true
        model.revealInTranscript("hello", at: .init(seconds: 1, segmentIndex: 1, textOffset: 12))
        #expect(model.currentSegmentID == 1)
        #expect(!model.find.isOpen)
        #expect(model.find.query.isEmpty)
    }

    /// The index matches a query's tokens one by one, so "Hello world" is a hit no segment contains verbatim.
    @Test("a query no segment holds verbatim still jumps, without opening Find")
    func revealJumpsOnAMultiWordQueryWithoutOpeningFind() {
        model.revealInTranscript("Goodbye Hello", at: .init(seconds: 1, segmentIndex: 1, textOffset: 12))
        #expect(model.currentSegmentID == 1)
        #expect(!model.find.isOpen)
        #expect(model.find.query.isEmpty)
    }

    @Test("a case-sensitive Find is not opened on a hit it would not find")
    func revealHonoursCaseSensitivity() {
        model.find.caseSensitive = true
        model.revealInTranscript("hello")
        #expect(!model.find.isOpen)
        #expect(model.currentSegmentID == nil)
    }

    /// The write lands before the route builds the transcript view, so the jump has to outlive it.
    @Test("a reveal with Find closed leaves the hit's segment pending for the transcript view")
    func revealLeavesAPendingRequest() {
        model.revealInTranscript("Goodbye Hello", at: .init(seconds: 1, segmentIndex: 1, textOffset: 12))
        #expect(!model.find.isOpen)
        #expect(model.currentSegmentID == 1)
        #expect(model.pendingRevealSegmentID == 1)
    }

    /// `installPlayer`'s first delivery lands after the reveal and covers t = 0.
    @Test("a paused player's ticks leave a revealed segment where it is")
    func revealSurvivesThePlayersTicks() {
        model.revealInTranscript("Goodbye Hello", at: .init(seconds: 1, segmentIndex: 1, textOffset: 12))
        model.updateCurrentSegment(time: 0)
        model.updateCurrentSegment(time: 0)
        #expect(model.currentSegmentID == 1)

        model.pendingRevealSegmentID = nil
        model.updateCurrentSegment(time: 0)
        #expect(model.currentSegmentID == 0)
    }

    /// The scrubber, the restart seek and skip all land on `seekPlayer`, and none of them presses play.
    @Test("a seek takes the selection back from a reveal")
    func aSeekEndsTheReveal() {
        model.revealInTranscript("Goodbye Hello", at: .init(seconds: 1, segmentIndex: 1, textOffset: 12))
        #expect(model.currentSegmentID == 1)

        model.seekPlayer(to: 2.5)

        #expect(model.pendingRevealSegmentID == nil)
        #expect(model.currentSegmentID == 2)
    }

    /// A summary run and the YouTube-subtitles path swap the transcript without touching the player.
    @Test("installing another stored transcript drops the reveal")
    func aTranscriptSwapEndsTheReveal() {
        model.revealInTranscript("Goodbye Hello", at: .init(seconds: 1, segmentIndex: 1, textOffset: 12))
        model.installStoredTranscript(Self.makeTranscript())
        #expect(model.pendingRevealSegmentID == nil)
    }

    /// Every entry the app opens installs or tears down a player before the reveal runs.
    @Test("opening another entry drops the reveal the last one carried")
    func revealDoesNotOutliveItsEntry() {
        model.revealInTranscript("Goodbye Hello", at: .init(seconds: 1, segmentIndex: 1, textOffset: 12))
        model.tearDownPlayer()
        #expect(model.pendingRevealSegmentID == nil)
    }

    /// The media's real length is backfilled into the transcript a moment after the entry opens.
    @Test("a duration backfill does not cancel the reveal")
    func revealSurvivesATranscriptPatch() {
        model.revealInTranscript("Goodbye Hello", at: .init(seconds: 1, segmentIndex: 1, textOffset: 12))
        var patched = model.transcript
        patched?.durationSeconds = 42
        model.transcript = patched
        #expect(model.pendingRevealSegmentID == 1)
    }

    /// The index counts segments the app never sees, so the time beside the hit decides which line it is.
    @Test("a stale segment index loses to the hit's time")
    func revealResolvesAStaleIndexByTime() {
        model.revealInTranscript("world", at: .init(seconds: 2, segmentIndex: 0, textOffset: 0))
        #expect(model.currentSegmentID == 2)
        #expect(model.pendingRevealSegmentID == 2)
    }

    /// A position from an index that no longer matches the transcript must not select a segment at random.
    @Test("a position past the end of the transcript falls back to the body")
    func revealIgnoresAStalePosition() {
        model.revealInTranscript("ornitorinco", at: .init(seconds: 9, segmentIndex: 99, textOffset: 900))
        #expect(!model.find.isOpen)
        #expect(model.currentSegmentID == nil)
        model.revealInTranscript("world", at: .init(seconds: 9, segmentIndex: 99, textOffset: 900))
        #expect(model.find.isOpen)
    }

    /// This phrase exists in `transcript.text`'s joined form but not inside either segment alone.
    @Test("a query straddling a segment boundary leaves Find closed")
    func revealSkipsAQueryStraddlingASegmentBoundary() {
        model.revealInTranscript("world. Hello")
        #expect(!model.find.isOpen)
        #expect(model.find.query.isEmpty)
    }

    @Test("Find folds accents and case until exact matching is on")
    func accentsFoldUnlessExact() {
        model.transcript = Self.makeTranscript(["Perché no.", "PERCHÉ sì.", "perche forse."])
        openFind(query: "perche")
        #expect(model.find.matches.map(\.segmentID) == [0, 1, 2])

        openFind(query: "perche", caseSensitive: true)
        #expect(model.find.matches.map(\.segmentID) == [2])

        openFind(query: "perché")
        #expect(model.find.matches.map(\.segmentID) == [0, 1, 2])
    }

    @Test("Replace All replaces what the folded Find counted")
    func replaceAllFollowsFoldedMatches() {
        model.transcript = Self.makeTranscript(["Perché no.", "perche forse."])
        openFind(query: "perche")
        model.find.replacement = "x"
        model.replaceAllMatches()
        #expect(model.transcript?.segments.map(\.text) == ["x no.", "x forse."])
    }

    @Test("opening at a hit starts Find on that hit, not the first one")
    func openAtHitLandsOnTheHit() {
        model.transcript = Self.makeTranscript(["budget uno.", "niente.", "il budget e il budget.", "budget ancora."])
        model.revealInTranscript(FindTarget(query: "budget", segmentIndex: 2, seconds: 2, occurrence: 1))
        model.find.rescanNow()

        #expect(model.find.matches.count == 4)
        #expect(model.find.currentMatchIndex == 2)
        #expect(model.find.currentMatch?.segmentID == 2)
        #expect(model.find.currentMatch?.range.lowerBound == 15)
        #expect(model.currentSegmentID == 2)
    }

    @Test("a hit's segment without a match starts Find on the next one")
    func openAtHitFallsForwardToTheNextMatch() {
        model.transcript = Self.makeTranscript(["budget uno.", "niente.", "il budget.", "budget ancora."])
        model.revealInTranscript(FindTarget(query: "budget", segmentIndex: 1, seconds: 1))
        model.find.rescanNow()

        #expect(model.find.currentMatch?.segmentID == 2)
    }

    @Test("a hit asked for before the transcript loads is applied when it does")
    func openAtHitWaitsForTheTranscript() {
        let find = TranscriptFinder()
        find.open(at: FindTarget(query: "budget", segmentIndex: 2, seconds: 2))
        find.transcript = Self.makeTranscript(["budget uno.", "niente.", "il budget.", "budget ancora."])
        find.rescanNow()

        #expect(find.currentMatch?.segmentID == 2)
    }

    /// `transcriptHasMatch` stops at the first hit instead of collecting every one like `findMatches`; the two must still agree on emptiness.
    @Test("the match probe agrees with a full scan's emptiness")
    func matchProbeAgreesWithFindMatches() {
        let transcript = Self.makeTranscript()
        for (query, caseSensitive) in [
            ("Hello", false), ("hello", true), ("ornitorinco", false), ("world. Hello", false), ("WORLD", false),
        ] {
            let expected = !transcript.findMatches(query, caseSensitive: caseSensitive).isEmpty
            #expect(
                AppModel.transcriptHasMatch(query, caseSensitive: caseSensitive, in: transcript.segments) == expected,
                "mismatch for \"\(query)\" caseSensitive=\(caseSensitive)"
            )
        }
        #expect(AppModel.transcriptHasMatch("", caseSensitive: false, in: transcript.segments) == false)
    }
}
