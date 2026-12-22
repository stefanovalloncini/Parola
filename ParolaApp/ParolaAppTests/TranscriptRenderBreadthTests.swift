import AppKit
import Foundation
import SwiftUI
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Transcript render breadth", .serialized)
struct TranscriptRenderBreadthTests {
    private func withIsolatedDefaults(_ body: (UserDefaults) async throws -> Void) async rethrows {
        let previous = DefaultsStore.current
        let suite = temporaryDefaults("test-render-breadth-")
        DefaultsStore.current = suite
        defer { DefaultsStore.current = previous }
        try await body(suite)
    }

    private func makeModel(_ defaults: UserDefaults) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("render-breadth"))
        model.libraryLoaded = true
        return model
    }

    private static func talk(segments count: Int = 40, timedWords: Bool = true) -> Transcript {
        Transcript(
            segments: (0..<count).map { index in
                let start = Double(index * 4)
                return TranscriptSegment(
                    id: index,
                    start: start,
                    end: start + 3.5,
                    text: "Turn number \(index) about the plan",
                    speaker: index.isMultiple(of: 2) ? "SPEAKER_00" : "SPEAKER_01",
                    words: timedWords ? ["Turn", "number", "\(index)", "about", "the", "plan"].enumerated().map { offset, word in
                        WordTiming(id: "\(index)-\(offset)", word: word, start: start + Double(offset) * 0.5, end: start + Double(offset) * 0.5 + 0.4, probability: 0.95)
                    } : nil
                )
            },
            language: "en",
            modelName: "stub",
            durationSeconds: Double(count * 4)
        )
    }

    private func open(_ transcript: Transcript, in model: AppModel) async throws -> LibraryEntry {
        let store = LibraryStore(libraryURL: model.library.libraryURL, extraIndexer: nil)
        let entry = try await store.add(transcript: transcript, audioSource: nil, category: .transcription)
        await model.library.dropCaches()
        await model.refreshLibraryAndWait()
        try await awaitGuarded("opening \(entry.id)") { _ = try await model.openEntry(entry.id) }
        await awaitGuarded("the open's library refresh") { await model.libraryRefreshTask?.value }
        model.phase = .ready
        return entry
    }

    private func probe(_ name: String, _ model: AppModel) -> Int { BodyProbe.counts(for: model)[name] ?? 0 }

    @Test("a library write that changes nothing the cards show re-runs none of them")
    func libraryWritesLeaveTheCardsAlone() async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            let entry = try await open(Self.talk(), in: model)
            let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 900)
            defer { hosted.close() }
            let drawn = await waitUntil { probe("SegmentCard", model) > 3 }
            #expect(drawn)
            await settle()

            BodyProbe.reset(for: model)
            model.patchLibraryEntry(id: entry.id) { $0.lastOpenedAt = Date() }
            model.patchLibraryEntry(id: entry.id) { $0.title = "Renamed" }
            await settle()
            #expect(probe("SegmentCard", model) == 0, "\(BodyProbe.counts(for: model))")
            #expect(probe("SegmentsScroll", model) == 0, "\(BodyProbe.counts(for: model))")
        }
    }

    @Test("a segment boundary re-runs the two cards that change and nothing above them")
    func aBoundaryTouchesTwoCards() async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            _ = try await open(Self.talk(), in: model)
            let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 900)
            defer { hosted.close() }
            let drawn = await waitUntil { probe("SegmentCard", model) > 3 }
            #expect(drawn)
            BodyProbe.reset(for: model)
            model.currentSegmentID = 1
            let first = await waitUntil { probe("SegmentCard", model) >= 1 }
            #expect(first)
            await settle()

            BodyProbe.reset(for: model)
            model.currentSegmentID = 2
            let second = await waitUntil { probe("SegmentCard", model) >= 1 }
            #expect(second)
            await settle()
            let rerun = probe("SegmentCard", model)
            #expect(rerun >= 1 && rerun <= 2, "\(BodyProbe.counts(for: model))")
            #expect(probe("SegmentsScroll", model) == 0, "\(BodyProbe.counts(for: model))")
        }
    }

    @Test("the word being spoken re-runs no card")
    func aWordTouchesNoCard() async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            _ = try await open(Self.talk(), in: model)
            model.settings.karaokeHighlight = true
            let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 900)
            defer { hosted.close() }
            let drawn = await waitUntil { probe("SegmentCard", model) > 3 }
            #expect(drawn)
            model.currentSegmentID = 2
            model.currentWordID = "2-0"
            await settle()

            BodyProbe.reset(for: model)
            for word in 1..<6 {
                model.currentWordID = "2-\(word)"
                await settle(for: .milliseconds(40))
            }
            #expect(probe("SegmentCard", model) == 0, "\(BodyProbe.counts(for: model))")
            #expect(probe("SegmentsScroll", model) == 0, "\(BodyProbe.counts(for: model))")
        }
    }

    @Test("the clock moving through the playing segment re-runs no card and moves the wash without touching the text or its layout", arguments: [false, true])
    func aTickMovesOnlyTheWash(timedWords: Bool) async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            _ = try await open(Self.talk(timedWords: timedWords), in: model)
            model.settings.karaokeHighlight = true
            model.installPlayer(for: URL(fileURLWithPath: "/tmp/TranscriptRenderBreadthTests.m4a"))
            let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 900)
            defer { hosted.close() }
            let drawn = await waitUntil { probe("SegmentCard", model) > 3 }
            #expect(drawn)
            model.playback.currentTime = 8
            model.playback.updateCurrentSegment(time: 8)
            await Self.update(hosted)
            let current = TranscriptTextMenuTests.textViews(in: hosted.host).first { $0.string.contains("number 2 ") }
            let text = try #require(current)
            let layout = try #require(text.layoutManager)
            let container = try #require(text.textContainer)
            let storage = try #require(text.textStorage)
            layout.ensureLayout(for: container)
            let segment = try #require(model.transcript?.segments[2])
            let edits = StorageEdits(storage)
            defer { edits.stop() }
            let passes = LayoutPasses()
            layout.delegate = passes
            let untouched = Sentinel()
            text.handlers.onDoubleClick = { untouched.fired = true }

            BodyProbe.reset(for: model)
            var washed: [String?] = []
            var expected: [String?] = []
            for step in 1...6 {
                let time = 8 + Double(step) * 0.5
                model.playback.currentTime = time
                model.playback.updateCurrentSegment(time: time)
                await Self.update(hosted)
                layout.ensureLayout(for: container)
                washed.append(Self.washedText(in: text) ?? Self.storedWash(in: text))
                expected.append(Self.spoken(in: segment, at: time))
            }
            layout.delegate = nil
            text.handlers.onDoubleClick?()
            #expect(untouched.fired, "SwiftUI updated the card's text view on a tick")
            #expect(probe("SegmentCard", model) == 0, "\(BodyProbe.counts(for: model))")
            #expect(probe("SegmentsScroll", model) == 0, "\(BodyProbe.counts(for: model))")
            #expect(edits.count == 0, "the tick rewrote the card's text \(edits.count) times")
            #expect(passes.count == 0, "the tick laid the card's text out again \(passes.count) times")
            #expect(washed == expected)
        }
    }

    @Test("playing on across segments, a card keeps its text view as it turns current and back, and a card left behind shows no wash, not even while its look animates", arguments: [false, true])
    func pastCardsLetGoOfTheWash(timedWords: Bool) async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            _ = try await open(Self.talk(timedWords: timedWords), in: model)
            model.settings.karaokeHighlight = true
            model.installPlayer(for: URL(fileURLWithPath: "/tmp/TranscriptRenderBreadthTests.m4a"))
            let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 1400)
            defer { hosted.close() }
            let drawn = await waitUntil { probe("SegmentCard", model) > 3 }
            #expect(drawn)
            @MainActor func texts(of segment: Int) -> [TranscriptNSTextView] {
                TranscriptTextMenuTests.textViews(in: hosted.host).filter { $0.string.contains("number \(segment) ") && $0.window != nil }
            }

            var replaced: Set<Int> = []
            var leftBehind: [String] = []
            var watchers: Set<Int> = []
            var first: [Int: TranscriptNSTextView] = [:]
            for card in 0..<8 { first[card] = texts(of: card).first }
            for segment in 0..<8 {
                for step in 0..<8 {
                    let time = Double(segment * 4) + Double(step) * 0.5
                    model.playback.currentTime = time
                    model.playback.updateCurrentSegment(time: time)
                    await Self.update(hosted)
                    for card in max(0, segment - 1)...segment {
                        let shown = texts(of: card)
                        if shown.count != 1 || shown.first !== first[card] { replaced.insert(card) }
                    }
                    watchers.insert(model.playback.clockWatcherCount)
                    for view in TranscriptTextMenuTests.textViews(in: hosted.host) where !view.string.contains("number \(segment) ") {
                        if let washed = Self.washedText(in: view) ?? Self.storedWash(in: view) {
                            leftBehind.append("at \(time) s: “\(washed)” in “\(view.string)”")
                        }
                    }
                }
            }
            #expect(replaced.isEmpty, "these cards built a new text view as they turned current or back: \(replaced.sorted())")
            #expect(leftBehind.isEmpty, "\(leftBehind.prefix(4))")
            let oneWatcherAtMost = watchers.allSatisfy { $0 <= 1 }
            #expect(oneWatcherAtMost, "clock watchers seen: \(watchers.sorted())")
        }
    }

    @Test("back to playback far down the list lands on the playing card and builds only the cards around it, not every card on the way")
    func farFollowBuildsFewCards() async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            _ = try await open(Self.talk(segments: 600), in: model)
            model.installPlayer(for: URL(fileURLWithPath: "/tmp/TranscriptRenderBreadthTests.m4a"))
            let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 900)
            defer { hosted.close() }
            let drawn = await waitUntil { probe("SegmentCard", model) > 3 }
            #expect(drawn)
            model.playback.isPlaying = true
            model.playback.suspendFollowing()
            model.playback.currentTime = 2001
            model.playback.updateCurrentSegment(time: 2001)
            await Self.update(hosted)

            BodyProbe.reset(for: model)
            model.playback.resumeFollowing()
            let landed = await waitUntil { visibleText(containing: "Turn number 500 about", in: hosted) }
            #expect(landed)
            #expect(probe("SegmentCard", model) <= 80, "\(BodyProbe.counts(for: model))")
        }
    }

    @Test("a scroll builds only the cards that come into view, and no card makes its menu until one is asked for")
    func scrollBuildsOnlyEnteringCards() async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            _ = try await open(Self.talk(segments: 300), in: model)
            let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 900)
            defer { hosted.close() }
            let drawn = await waitUntil { probe("SegmentCard", model) > 3 }
            #expect(drawn)
            await settle()
            let scroll = try #require(Self.scrollView(in: hosted.host))
            let clip = scroll.contentView

            BodyProbe.reset(for: model)
            var entered = 0
            for _ in 0..<40 {
                let before = Self.cardTexts(in: hosted.host)
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + 45))
                scroll.reflectScrolledClipView(clip)
                hosted.host.layoutSubtreeIfNeeded()
                hosted.window.displayIfNeeded()
                entered += Self.cardTexts(in: hosted.host).subtracting(before).count
            }
            let last = Self.cardTexts(in: hosted.host)
            await settle()
            entered += Self.cardTexts(in: hosted.host).subtracting(last).count
            #expect(entered >= 10, "the scroll brought in \(entered) cards")
            #expect(probe("SegmentCard", model) <= entered, "\(entered) cards came into view: \(BodyProbe.counts(for: model))")
            #expect(probe("SegmentCard.menu", model) == 0, "\(BodyProbe.counts(for: model))")
        }
    }

    private final class PointerWitness {
        var wasSeen = false
    }

    @Test("a scroll under a resting pointer lights none of the cards it carries past, and the one it stops on shows its buttons")
    func scrollUnderThePointerLightsOnlyTheLastCard() async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            _ = try await open(Self.talk(segments: 300), in: model)
            let pointer = PointerWitness()
            let hosted = HostedWindow(
                SegmentsScroll(host: .main(model)).environment(model).onHover { if $0 { pointer.wasSeen = true } },
                width: 700, height: 900, toolbar: true, pointer: NSPoint(x: 350, y: 450)
            )
            defer { hosted.close() }
            let drawn = await waitUntil { probe("SegmentCard", model) > 3 }
            #expect(drawn)
            await settle()
            let scroll = try #require(Self.scrollView(in: hosted.host))
            let clip = scroll.contentView

            BodyProbe.reset(for: model)
            var entered = 0
            for _ in 0..<60 {
                let before = Self.cardTexts(in: hosted.host)
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + 45))
                scroll.reflectScrolledClipView(clip)
                hosted.host.layoutSubtreeIfNeeded()
                hosted.window.displayIfNeeded()
                // SwiftUI asks where the pointer is between two turns of the run loop.
                try await Task.sleep(for: .milliseconds(10))
                entered += Self.cardTexts(in: hosted.host).subtracting(before).count
            }
            #expect(entered >= 20, "the scroll brought in \(entered) cards")
            // The first step can light the card already under the pointer, and the next one puts it out.
            #expect(probe("SegmentCard", model) <= entered + 2, "\(entered) cards came into view: \(BodyProbe.counts(for: model))")

            // With hundreds of tests in one app, AppKit can leave a window out of a pointer that never moved.
            guard pointer.wasSeen else { return }
            let shown = await waitUntil(timeoutMs: 5000) {
                HostedAccessibility.elements(in: hosted.host).count { $0.identifier?.hasSuffix("Card.Button.Edit") == true } == 1
            }
            #expect(shown)
        }
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        view as? NSScrollView ?? view.subviews.lazy.compactMap(scrollView(in:)).first
    }

    private static func cardTexts(in view: NSView) -> Set<String> {
        Set(TranscriptTextMenuTests.textViews(in: view).filter { $0.window != nil && !$0.string.isEmpty }.map(\.string))
    }

    /// Runs the SwiftUI update a model change scheduled, so a check straight after it sees what that update did.
    private static func update(_ hosted: HostedWindow) async {
        await Task.yield()
        hosted.host.layoutSubtreeIfNeeded()
    }

    /// A wash written into the text storage rather than drawn over it.
    private static func storedWash(in view: TranscriptNSTextView) -> String? {
        guard let storage = view.textStorage, storage.length > 0 else { return nil }
        var found: String?
        storage.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if value != nil { found = (storage.string as NSString).substring(with: range); stop.pointee = true }
        }
        return found
    }

    /// The characters under a drawing-only wash, which is how the spoken word is marked.
    private static func washedText(in view: TranscriptNSTextView) -> String? {
        guard let layout = view.layoutManager, let storage = view.textStorage else { return nil }
        var index = 0
        while index < storage.length {
            var run = NSRange()
            let wash = layout.temporaryAttribute(.backgroundColor, atCharacterIndex: index, effectiveRange: &run)
            if wash != nil { return (storage.string as NSString).substring(with: run) }
            index = max(NSMaxRange(run), index + 1)
        }
        return nil
    }

    /// The timed word at `time`, or without timings the token the clock's share of the segment has reached, with the space after it.
    private static func spoken(in segment: TranscriptSegment, at time: Double) -> String? {
        if segment.words != nil { return segment.word(at: time)?.word }
        let tokens = SegmentCard.syntheticKaraokeTokens(segment.text)
        var running = 0
        let cumulative = tokens.map { running += $0.count; return running }
        let index = SegmentCard.syntheticKaraokeIndex(cumulativeChars: cumulative, progress: (time - segment.start) / (segment.end - segment.start))
        return tokens[index] + (index == tokens.count - 1 ? "" : " ")
    }

    @Test("the selected entry's favorites, notes and speaker map are stored copies that follow the library and the selection")
    func selectedEntryMirrors() async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            let entry = try await open(Self.talk(segments: 6), in: model)
            let person = UUID()
            model.patchLibraryEntry(id: entry.id) {
                $0.favoriteSegments = [1, 4]
                $0.segmentNotes = ["2": "check this"]
                $0.speakerAssignments = ["SPEAKER_00": person]
            }
            #expect(model.selectedEntryFavorites == [1, 4])
            #expect(model.isSegmentFavorite(4) && !model.isSegmentFavorite(0))
            #expect(model.favoriteSegmentIDs == [1, 4])
            #expect(model.currentSegmentNote(for: 2) == "check this")
            #expect(model.currentSegmentNote(for: 1) == nil)
            #expect(model.peopleController.speakerAssignments == ["SPEAKER_00": person])
            #expect(model.selectedEntryHasFavorites)

            model.selectedEntryID = nil
            #expect(model.selectedEntryFavorites.isEmpty && model.selectedEntryNotes.isEmpty && model.peopleController.speakerAssignments.isEmpty)
            #expect(!model.selectedEntryHasFavorites)
            model.selectedEntryID = entry.id
            #expect(model.selectedEntryFavorites == [1, 4])
        }
    }

    @Test("the people order is built when the directory or the usage counts change, not when it is read")
    func peopleOrderIsStored() async throws {
        await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            let people = (0..<25).map { index in
                Person(name: "Person \(String(format: "%02d", (index * 7) % 25))", lastUsedAt: Date(timeIntervalSince1970: Double(index * 100)))
            }
            model.peopleController.people = people
            let builds = model.peopleController.peopleOrderBuilds
            for _ in 0..<50 {
                _ = model.peopleController.peopleByUse
                _ = model.peopleController.personMenuChoices(limit: 10)
                _ = model.peopleController.segmentSpeakerChoices(peopleLimit: 10)
            }
            #expect(model.peopleController.peopleOrderBuilds == builds)

            let newest = people.sorted { $0.lastUsedAt > $1.lastUsedAt }
            #expect(model.peopleController.peopleByUse == newest)
            let choices = model.peopleController.personMenuChoices(excluding: [newest[0].name], limit: 10)
            let offered = newest.filter { $0.name != newest[0].name }
            #expect(choices.top == Array(offered.prefix(10)))
            let expectedMore = offered.dropFirst(10).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            #expect(choices.more == expectedMore)

            model.peopleController.people = people + [Person(name: "Zed")]
            #expect(model.peopleController.peopleOrderBuilds == builds + 1)
            let hasZed = model.peopleController.peopleByUse.contains { $0.name == "Zed" }
            #expect(hasZed)
        }
    }

    private func visibleText(containing text: String, in hosted: HostedWindow) -> Bool {
        hosted.host.layoutSubtreeIfNeeded()
        let window = hosted.window.frame
        return HostedAccessibility.elements(in: hosted.host).contains { element in
            element.words.contains { $0.contains(text) } && element.frame.intersects(window)
                && element.frame.height < window.height * 1.5
        }
    }

    @Test("a search hit far down brings its segment on screen in both layouts", arguments: [(200, 180), (400, 380)])
    func revealScrollsToTheHit(count: Int, hit: Int) async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            _ = try await open(Self.talk(segments: count), in: model)
            model.pendingRevealSegmentID = hit
            let cards = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 900)
            defer { cards.close() }
            let cardShown = await waitUntil { visibleText(containing: "Turn number \(hit) about", in: cards) }
            #expect(cardShown, "card \(hit) never reached the screen")

            model.pendingRevealSegmentID = nil
            model.pendingRevealSegmentID = hit - 1
            let paragraphs = HostedWindow(ContinuousTranscriptView(host: .main(model)).environment(model), width: 700, height: 900)
            defer { paragraphs.close() }
            let chunkShown = await waitUntil { visibleText(containing: "Turn number \(hit - 1) about", in: paragraphs) }
            #expect(chunkShown, "the chunk holding \(hit - 1) never reached the screen")
        }
    }

    private func startReading(_ model: AppModel, from segment: Int? = nil) async {
        model.readAloud.mockVoice?.install(msPerUnit: 60_000, failAtUnit: nil)
        await model.readAloud(ReadAloudRequest(kind: .transcript, fromSegment: segment))
        await waitUntil { model.readAloud.state == .reading }
    }

    private func pillShows(in hosted: HostedWindow) -> Bool {
        hosted.host.layoutSubtreeIfNeeded()
        return HostedAccessibility.elements(in: hosted.host).contains {
            $0.identifier?.hasSuffix("Reading.Button.BackToReading") == true
        }
    }

    @Test("a sentence change re-runs only the cards that gain or lose the reading highlight")
    func readingTouchesTwoCards() async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            _ = try await open(Self.talk(), in: model)
            let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 900)
            defer { hosted.close() }
            let drawn = await waitUntil { probe("SegmentCard", model) > 3 }
            #expect(drawn)
            await startReading(model)
            await settle()

            BodyProbe.reset(for: model)
            await model.skipReading(by: 1)
            await waitUntil { model.readAloud.item?.unitIndex == 1 }
            await settle()
            #expect(probe("SegmentCard", model) >= 1 && probe("SegmentCard", model) <= 2, "\(BodyProbe.counts(for: model))")
            #expect(probe("SegmentCardSlot", model) <= 2, "\(BodyProbe.counts(for: model))")
            #expect(probe("SegmentsScroll", model) == 0, "\(BodyProbe.counts(for: model))")
            await model.stopReading()
        }
    }

    @Test("the reading brings its sentence on screen while following, in both layouts", arguments: [(200, 150), (400, 300)])
    func followBringsTheSentenceIn(count: Int, from: Int) async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            _ = try await open(Self.talk(segments: count), in: model)
            let cards = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 900)
            defer { cards.close() }
            await waitUntil { probe("SegmentCard", model) > 3 }
            await startReading(model, from: from)
            #expect(model.readAloud.isFollowing)
            let cardShown = await waitUntil(timeoutMs: 30_000) { visibleText(containing: "Turn number \(from) about", in: cards) }
            #expect(cardShown, "card \(from) never reached the screen: \(String(describing: model.readAloud.item)) following \(model.readAloud.isFollowing) highlight \(String(describing: model.readingHighlights())) key \(model.readingViewKey) words \(HostedAccessibility.words(in: cards.host).prefix(12))")
            await settle(for: .seconds(1))
            #expect(model.readAloud.isFollowing, "the follow scroll counted as the user's")
            await model.stopReading()

            let paragraphs = HostedWindow(ContinuousTranscriptView(host: .main(model)).environment(model), width: 700, height: 900)
            defer { paragraphs.close() }
            await settle()
            await startReading(model, from: from - 1)
            let chunkShown = await waitUntil(timeoutMs: 30_000) { visibleText(containing: "Turn number \(from - 1) about", in: paragraphs) }
            #expect(chunkShown, "the chunk holding \(from - 1) never reached the screen")
            await settle(for: .seconds(1))
            #expect(model.readAloud.isFollowing, "the follow scroll counted as the user's")
            await model.stopReading()
        }
    }

    @Test("a user scroll away from the sentence shows the pill, the app's own scroll does not, and the pill brings the sentence back")
    func pillAfterAUserScroll() async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            _ = try await open(Self.talk(segments: 200), in: model)
            let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 900)
            defer { hosted.close() }
            await waitUntil { probe("SegmentCard", model) > 3 }
            await startReading(model)
            let first = await waitUntil { visibleText(containing: "Turn number 0 about", in: hosted) }
            #expect(first)
            #expect(!pillShows(in: hosted))

            model.readAloud.requestScroll(to: .bottom, asUser: false)
            await settle(for: .milliseconds(600))
            #expect(model.readAloud.isFollowing, "the app's own scroll counted as the user's")
            #expect(!pillShows(in: hosted))

            model.readAloud.requestScroll(to: .bottom, asUser: true)
            await waitUntil { !model.readAloud.isFollowing }
            let shown = await waitUntil { pillShows(in: hosted) }
            #expect(shown)

            let away = await waitUntil(timeoutMs: 30_000) { !visibleText(containing: "Turn number 0 about", in: hosted) }
            #expect(away)

            model.followReading()
            #expect(model.readAloud.isFollowing)
            let back = await waitUntil(timeoutMs: 30_000) { visibleText(containing: "Turn number 0 about", in: hosted) }
            #expect(back, "the sentence never came back")
            let gone = await waitUntil(timeoutMs: 30_000) { !pillShows(in: hosted) }
            #expect(gone, "following \(model.readAloud.isFollowing) pending \(model.readAloud.revealPending)")
            await model.stopReading()
        }
    }

    @Test("the pill or Open into a view built after the request lands on the sentence", arguments: [true, false])
    func revealIntoAFreshView(segments: Bool) async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            _ = try await open(Self.talk(segments: 200), in: model)
            await startReading(model, from: 150)
            model.readAloud.userScrolled()
            model.followReading()
            #expect(model.readAloud.revealPending)

            let hosted = segments
                ? HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 900)
                : HostedWindow(ContinuousTranscriptView(host: .main(model)).environment(model), width: 700, height: 900)
            defer { hosted.close() }
            let shown = await waitUntil(timeoutMs: 30_000) { visibleText(containing: "Turn number 150 about", in: hosted) }
            #expect(shown, "the sentence never reached the screen")
            let consumed = await waitUntil(timeoutMs: 30_000) { !model.readAloud.revealPending }
            #expect(consumed)
            await model.stopReading()
        }
    }

    @Test("a search jump while following turns following off and offers the way back")
    func findDetaches() async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            _ = try await open(Self.talk(segments: 200), in: model)
            let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 900)
            defer { hosted.close() }
            await waitUntil { probe("SegmentCard", model) > 3 }
            await startReading(model)
            #expect(model.readAloud.isFollowing)

            model.pendingRevealSegmentID = 150
            let detached = await waitUntil(timeoutMs: 30_000) { !model.readAloud.isFollowing }
            #expect(detached)
            let shown = await waitUntil(timeoutMs: 30_000) { pillShows(in: hosted) }
            #expect(shown)
            await model.stopReading()
        }
    }

    @Test("coming back to the entry shows the highlight and the pill, and the view does not jump")
    func comingBack() async throws {
        try await withIsolatedDefaults { defaults in
            let model = makeModel(defaults)
            let entry = try await open(Self.talk(segments: 200), in: model)
            let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 900)
            defer { hosted.close() }
            await waitUntil { probe("SegmentCard", model) > 3 }
            await startReading(model)
            model.readAloud.requestScroll(to: .bottom, asUser: true)
            await waitUntil { pillShows(in: hosted) }

            model.readAloud.transcriptViewHidden()
            model.readAloud.transcriptViewShown(entryKey: entry.id)
            await model.skipReading(by: 1)
            await waitUntil { model.readAloud.item?.unitIndex == 1 }
            await settle()
            #expect(!model.readAloud.isFollowing)
            #expect(pillShows(in: hosted))
            #expect(!visibleText(containing: "Turn number 1 about", in: hosted))
            await model.stopReading()
        }
    }
}

/// Counts the edits a text storage processes, attribute-only ones included.
@MainActor
private final class StorageEdits {
    private(set) var count = 0
    private var observer: NSObjectProtocol?

    init(_ storage: NSTextStorage) {
        observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.count += 1 }
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

/// Counts the layout passes a layout manager completes, which it runs only after its layout was invalidated.
private final class LayoutPasses: NSObject, NSLayoutManagerDelegate {
    var count = 0

    func layoutManager(_ layoutManager: NSLayoutManager, didCompleteLayoutFor textContainer: NSTextContainer?, atEnd layoutFinishedFlag: Bool) {
        count += 1
    }
}

/// Stays set only while nothing replaces the handler it was handed.
@MainActor
private final class Sentinel {
    var fired = false
}
