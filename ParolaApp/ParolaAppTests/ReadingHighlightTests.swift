import Foundation
import Observation
import ParolaCore
import SwiftUI
import Synchronization
import Testing
@testable import Parola

@MainActor
@Suite("Reading highlight and following")
struct ReadingHighlightTests {
    private static func anchored(_ anchor: ReadingAnchor, _ location: Int = 0, _ length: Int = 5) -> ReadingUnit.Anchored {
        .init(anchor: anchor, range: NSRange(location: location, length: length))
    }

    private static func plan(
        source: ReadingSource = .transcript(fromSegment: nil),
        entryID: String = "entry",
        units: [[ReadingUnit.Anchored]]
    ) -> ReadAloudController.Plan {
        ReadAloudController.Plan(
            entryID: entryID,
            source: source,
            title: "Weekly sync",
            language: "en",
            units: units.enumerated().map { index, anchors in
                ReadingUnit(id: index, text: "Sentence number \(index).", anchors: anchors, language: "en", pauseAfter: 0.1)
            }
        )
    }

    private static let segments = Self.plan(units: [
        [anchored(.segment(0), 0, 12)],
        [anchored(.segment(0), 13, 9), anchored(.segment(1), 0, 4)],
        [anchored(.segment(2))],
    ])

    // MARK: - highlights(entryID:paneMode:)

    @Test("a transcript reading highlights its sentence for the entry being read, on the Transcript pane only")
    func transcriptSource() async throws {
        let rig = ReadAloudRig()
        await rig.start(Self.segments)

        let highlight = try #require(rig.controller.highlights(entryID: "entry", paneMode: .transcript))
        #expect(highlight.spans == [.init(segmentID: 0, range: NSRange(location: 0, length: 12), inTranslation: false)])
        #expect(highlight.primarySegmentID == 0)
        #expect(rig.controller.highlights(entryID: "other", paneMode: .transcript) == nil)
        #expect(rig.controller.highlights(entryID: "entry", paneMode: .summary) == nil)
        #expect(rig.controller.highlights(entryID: "entry", paneMode: .chat) == nil)
    }

    @Test("a summary reading highlights nothing in the transcript")
    func summarySource() async {
        let rig = ReadAloudRig()
        await rig.start(Self.plan(source: .summary, units: [[Self.anchored(.summaryParagraph(0))]]))

        #expect(rig.controller.highlights(entryID: "entry", paneMode: .transcript) == nil)
        #expect(rig.controller.currentHighlight == nil)
    }

    @Test("a unit that spans two segments highlights a range in each, the first being the one to follow")
    func spansSeveralSegments() async throws {
        let rig = ReadAloudRig()
        await rig.start(Self.segments)
        await rig.controller.skip(by: 1)
        await waitUntil { rig.controller.item?.unitIndex == 1 }

        let highlight = try #require(rig.controller.highlights(entryID: "entry", paneMode: .transcript))
        #expect(highlight.spans.map(\.segmentID) == [0, 1])
        #expect(highlight.spans[0].range == NSRange(location: 13, length: 9))
        #expect(highlight.parts[0]?.isPrimary == true)
        #expect(highlight.parts[1]?.isPrimary == false)
    }

    @Test("a translation reading marks the translation text side by side and the original segment otherwise")
    func translationSource() async throws {
        let rig = ReadAloudRig()
        await rig.start(Self.plan(
            source: .translation(language: "it"),
            units: [[Self.anchored(.translation(segmentID: 3), 4, 10)]]
        ))

        let highlight = try #require(rig.controller.highlights(entryID: "entry", paneMode: .transcript))
        let part = try #require(highlight.parts[3])
        #expect(part.marks(sideBySide: true) == .init(original: nil, translation: NSRange(location: 4, length: 10)))
        #expect(part.marks(sideBySide: false) == .init(original: .whole, translation: nil))
    }

    @Test("the highlight stays while paused and goes when the reading stops")
    func pausedAndStopped() async {
        let rig = ReadAloudRig()
        await rig.start(Self.segments)
        await rig.controller.pause()
        #expect(rig.controller.highlights(entryID: "entry", paneMode: .transcript) != nil)

        await rig.controller.stop()
        #expect(rig.controller.highlights(entryID: "entry", paneMode: .transcript) == nil)
    }

    @Test("a pause after a sentence belongs to it: the highlight moves when the next sentence starts, not when the audio ends")
    func pauseBelongsToTheSentence() async throws {
        let rig = ReadAloudRig()
        await rig.start(Self.segments)
        await waitUntil { !rig.sink.pending.isEmpty }

        rig.clock.advance(by: .seconds(30))
        await settle(for: .milliseconds(50))
        #expect(rig.controller.item?.unitIndex == 0)
        #expect(rig.controller.highlights(entryID: "entry", paneMode: .transcript)?.primarySegmentID == 0)
        #expect(rig.controller.highlights(entryID: "entry", paneMode: .transcript)?.spans.count == 1)

        rig.sink.completeNextUnit()
        await waitUntil { rig.controller.item?.unitIndex == 1 }
        #expect(rig.controller.highlights(entryID: "entry", paneMode: .transcript)?.spans.count == 2)
    }

    // MARK: - isFollowing

    @Test("following starts with the reading, a user scroll ends it, the pill and Open turn it back on")
    func followingTransitions() async {
        let rig = ReadAloudRig()
        let controller = rig.controller
        #expect(!controller.isFollowing)

        controller.transcriptViewShown(entryKey: "entry")
        await rig.start(Self.segments)
        #expect(controller.isFollowing)

        controller.userScrolled()
        #expect(!controller.isFollowing)

        controller.requestReveal()
        #expect(controller.isFollowing && controller.revealPending)
        controller.consumeReveal()
        #expect(controller.isFollowing && !controller.revealPending)

        await controller.stop()
        #expect(!controller.isFollowing && !controller.revealPending)
    }

    @Test("a user scroll with nothing being read changes nothing, and a reveal with nothing being read asks for nothing")
    func nothingToFollow() {
        let rig = ReadAloudRig()
        rig.controller.userScrolled()
        rig.controller.requestReveal()
        #expect(!rig.controller.isFollowing && !rig.controller.revealPending)
    }

    @Test("leaving the entry and coming back leaves following off; the reading carries on and nothing scrolls")
    func entrySwitchAndBack() async {
        let rig = ReadAloudRig()
        let controller = rig.controller
        controller.transcriptViewShown(entryKey: "entry")
        await rig.start(Self.segments)
        #expect(controller.isFollowing)

        controller.transcriptViewShown(entryKey: "other")
        #expect(!controller.isFollowing)
        #expect(controller.state == .reading)

        controller.transcriptViewShown(entryKey: "entry")
        #expect(!controller.isFollowing)
        #expect(controller.highlights(entryID: "entry", paneMode: .transcript) != nil)
    }

    @Test("leaving for Summary or Chat and coming back leaves following off")
    func paneSwitchAndBack() async {
        let rig = ReadAloudRig()
        let controller = rig.controller
        controller.transcriptViewShown(entryKey: "entry")
        await rig.start(Self.segments)

        controller.transcriptViewHidden()
        #expect(controller.highlights(entryID: "entry", paneMode: .summary) == nil)
        controller.transcriptViewShown(entryKey: "entry")
        #expect(!controller.isFollowing)
    }

    @Test("Open from another entry keeps following on when the view arrives after the request")
    func openFromAnotherEntry() async {
        let rig = ReadAloudRig()
        let controller = rig.controller
        controller.transcriptViewShown(entryKey: "other")
        await rig.start(Self.segments)

        controller.requestReveal()
        controller.transcriptViewShown(entryKey: "entry")
        #expect(controller.isFollowing && controller.revealPending)
    }

    @Test("a reading that ends or fails clears following")
    func endingClearsFollowing() async {
        let rig = ReadAloudRig()
        await rig.start(Self.plan(units: [[Self.anchored(.segment(0))]]))
        #expect(rig.controller.isFollowing)

        await rig.finishUnit()
        await waitUntil { rig.controller.state == .idle }
        #expect(!rig.controller.isFollowing)
    }

    // MARK: - narrow invalidation

    @Test("a sentence change wakes only the segments that gain or lose the highlight")
    func slotsAreNarrow() async {
        let rig = ReadAloudRig()
        let slots = (0...3).map { rig.controller.highlightSlot(forSegment: $0) }
        await rig.start(Self.plan(units: [[Self.anchored(.segment(0))], [Self.anchored(.segment(1))], [Self.anchored(.segment(2))]]))
        #expect(slots.map { $0.part != nil } == [true, false, false, false])

        let woken = Mutex<Set<Int>>([])
        func watch() {
            for (index, slot) in slots.enumerated() {
                withObservationTracking { _ = slot.part } onChange: { woken.withLock { _ = $0.insert(index) } }
            }
        }
        watch()
        await rig.controller.skip(by: 1)
        await waitUntil { rig.controller.item?.unitIndex == 1 }
        #expect(woken.withLock { $0 } == [0, 1])
        #expect(slots.map { $0.part != nil } == [false, true, false, false])
    }

    // MARK: - rules

    @Test("the follow band: a sentence is left alone inside the middle band and brought back outside it", arguments: [
        (CGRect(x: 0, y: 200, width: 600, height: 40), true),
        (CGRect(x: 0, y: 190, width: 600, height: 40), true),
        (CGRect(x: 0, y: 100, width: 600, height: 40), false),
        (CGRect(x: 0, y: 640, width: 600, height: 40), false),
        (CGRect(x: 0, y: 700, width: 600, height: 40), false),
        (CGRect(x: 0, y: -300, width: 600, height: 40), false),
    ] as [(CGRect, Bool)])
    func band(sentence: CGRect, staysPut: Bool) {
        #expect(ReadingFollowRules.needsScroll(sentence: sentence, viewport: CGSize(width: 600, height: 900)) == !staysPut)
    }

    @Test("a sentence taller than the band only needs a scroll when its top leaves the band")
    func tallSentence() {
        let viewport = CGSize(width: 600, height: 900)
        #expect(!ReadingFollowRules.needsScroll(sentence: CGRect(x: 0, y: 270, width: 600, height: 500), viewport: viewport))
        #expect(ReadingFollowRules.needsScroll(sentence: CGRect(x: 0, y: 100, width: 600, height: 500), viewport: viewport))
    }

    @Test("a sentence nobody has placed yet needs a scroll")
    func unplaced() {
        #expect(ReadingFollowRules.needsScroll(sentence: nil, viewport: CGSize(width: 600, height: 900)))
    }

    @Test("the scroll puts the sentence at its resting point")
    func offset() {
        let offset = ReadingFollowRules.offset(
            placing: CGRect(x: 0, y: 700, width: 600, height: 40), viewport: CGSize(width: 600, height: 1000), visibleTop: 2000
        )
        #expect(offset == 2400)
        #expect(ReadingFollowRules.offset(placing: CGRect(x: 0, y: -50, width: 1, height: 1), viewport: CGSize(width: 1, height: 100), visibleTop: 10) == 0)
    }

    @Test("a follow gliding to a place is not asked again for the same place, only for another one")
    func followInFlight() {
        #expect(ReadingFollowRules.asksAgain(for: 809.6, inFlight: nil))
        #expect(!ReadingFollowRules.asksAgain(for: 809.6, inFlight: 809.6))
        #expect(!ReadingFollowRules.asksAgain(for: 812, inFlight: 809.6))
        #expect(ReadingFollowRules.asksAgain(for: 900, inFlight: 809.6))
    }

    @Test("the pill shows when this view reads, following is off and the sentence is out of view", arguments: [
        (true, false, CGRect(x: 0, y: 1500, width: 600, height: 40), true),
        (true, false, CGRect(x: 0, y: -500, width: 600, height: 40), true),
        (true, false, nil, true),
        (true, false, CGRect(x: 0, y: 300, width: 600, height: 40), false),
        (true, false, CGRect(x: 0, y: 880, width: 600, height: 40), false),
        (true, true, CGRect(x: 0, y: 1500, width: 600, height: 40), false),
        (false, false, CGRect(x: 0, y: 1500, width: 600, height: 40), false),
        (false, false, nil, false),
    ] as [(Bool, Bool, CGRect?, Bool)])
    func pillTable(readsHere: Bool, following: Bool, sentence: CGRect?, shows: Bool) {
        let shown = ReadingFollowRules.pillShows(
            readsHere: readsHere, isFollowing: following, sentence: sentence, viewport: CGSize(width: 600, height: 900)
        )
        #expect(shown == shows)
    }

    @Test("the pill's arrow points toward the sentence")
    func arrow() {
        #expect(ReadingFollowRules.pointsUp(sentence: CGRect(x: 0, y: -400, width: 1, height: 40)))
        #expect(!ReadingFollowRules.pointsUp(sentence: CGRect(x: 0, y: 1200, width: 1, height: 40)))
        #expect(ReadingFollowRules.pointsUp(sentence: CGRect(x: 0, y: -10, width: 1, height: 40), topInset: 60))
        #expect(!ReadingFollowRules.pointsUp(sentence: CGRect(x: 0, y: -10, width: 1, height: 40)))
        #expect(!ReadingFollowRules.pointsUp(sentence: nil))
        #expect(ReadingFollowRules.pointsUp(sentence: nil, lastSide: .above))
        #expect(!ReadingFollowRules.pointsUp(sentence: nil, lastSide: .below))
    }

    @Test("a card that leaves above the view leaves the arrow pointing up")
    func arrowRemembersTheSide() {
        let metrics = ReadingFollowMetrics()
        metrics.expect(.init(key: 4, span: 0...1))
        metrics.report(key: 4, frame: CGRect(x: 0, y: 300, width: 600, height: 100))
        metrics.clear(key: 4)
        metrics.scrolled(to: 5000)
        #expect(metrics.sentence == nil && metrics.pointsUp)

        metrics.scrolled(to: 0)
        #expect(!metrics.pointsUp)
    }

    @Test("metrics place the sentence inside its anchor and forget an anchor that is not the target")
    func metrics() {
        let metrics = ReadingFollowMetrics()
        metrics.expect(.init(key: 4, span: 0.25...0.5))
        metrics.report(key: 4, frame: CGRect(x: 0, y: 100, width: 600, height: 400))
        #expect(metrics.sentence == CGRect(x: 0, y: 200, width: 600, height: 100))

        metrics.expect(.init(key: 5, span: 0...1))
        #expect(metrics.sentence == nil)
        metrics.report(key: 4, frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(metrics.sentence == nil)
        metrics.report(key: 5, frame: CGRect(x: 0, y: 10, width: 600, height: 50))
        metrics.clear(key: 4)
        #expect(metrics.sentence == CGRect(x: 0, y: 10, width: 600, height: 50))
        metrics.clear(key: 5)
        #expect(metrics.sentence == nil)
    }

    // MARK: - ranges and text

    @Test("a stored range maps into the trimmed text, clamped to it", arguments: [
        ("  Hello there. Bye.", NSRange(location: 2, length: 12), 0..<12),
        ("  Hello there. Bye.", NSRange(location: 0, length: 7), 0..<5),
        ("Hello there. Bye.", NSRange(location: 13, length: 4), 13..<17),
        ("Hello", NSRange(location: 3, length: 40), 3..<5),
    ] as [(String, NSRange, Range<Int>)])
    func bodyRange(raw: String, range: NSRange, expected: Range<Int>) {
        #expect(ReadingHighlightStyle.bodyRange(of: range, in: raw) == expected)
    }

    @Test("a range counts characters, not UTF-16 units")
    func emoji() {
        let raw = "Hi 👋 there. Next."
        let range = NSRange(location: (raw as NSString).range(of: "Next.").location, length: 5)
        #expect(ReadingHighlightStyle.bodyRange(of: range, in: raw) == 12..<17)
    }

    @Test("a range past the text or empty marks nothing")
    func noRange() {
        #expect(ReadingHighlightStyle.bodyRange(of: NSRange(location: 40, length: 3), in: "Short") == nil)
        #expect(ReadingHighlightStyle.bodyRange(of: NSRange(location: 2, length: 0), in: "Short") == nil)
        #expect(ReadingHighlightStyle.bodyRange(of: .whole, in: "   ") == nil)
    }

    @Test("the wash lands on the marked characters and nowhere else")
    func washedText() {
        let text = ReadingHighlightStyle.attributed(
            " One two three.", extent: .range(NSRange(location: 5, length: 3)), wash: .red
        )
        let washed = text.runs.filter { $0.backgroundColor != nil }.map { String(text[$0.range].characters) }
        #expect(washed == ["two"])
    }

    @Test("a wash the playback highlight's colour doesn't touch survives it")
    func coexistsWithPlayback() {
        let segments = [
            TranscriptSegment(id: 0, start: 0, end: 1, text: "First one. Second one."),
            TranscriptSegment(id: 1, start: 1, end: 2, text: "Third."),
        ]
        var chunks = ContinuousChunks.build(
            segments: segments, useSpeakerColor: false, primaryText: .primary,
            favoriteColor: .orange, favorites: [], translations: [:], translationColor: .gray
        )
        let index = ContinuousChunks.chunkIndexBySegment(for: chunks)
        let placement = ContinuousChunks.readingPlacement(
            for: ReadingHighlight(entryID: "e", anchors: [Self.anchored(.segment(0), 11, 11)]),
            in: chunks, chunkIndexBySegment: index, sideBySide: false
        )
        #expect(placement.painted == [.init(chunk: 0, offsets: 11..<22, inTranslation: false)])
        #expect(placement.target?.key == 0)

        ReadingHighlightStyle.paint(&chunks[0].text, offsets: 11..<22, wash: .red)
        ContinuousChunks.moveHighlight(
            in: &chunks, chunkIndexBySegment: index, from: nil, to: 0, highlightColor: .blue
        )

        let text = chunks[0].text
        let washed = text.runs.filter { $0.backgroundColor != nil }.map { String(text[$0.range].characters) }
        let tinted = text.runs.filter { $0.foregroundColor == .blue }.map { String(text[$0.range].characters) }
        #expect(washed == ["Second one."])
        #expect(tinted.joined() == "First one. Second one.")
    }

    @Test("the placement is the sentence's share of its chunk, and a segment outside the chunks is skipped")
    func placementFraction() throws {
        let segments = (0..<4).map { TranscriptSegment(id: $0, start: Double($0), end: Double($0) + 1, text: "Sentence \($0).") }
        let chunks = ContinuousChunks.build(
            segments: segments, useSpeakerColor: false, primaryText: .primary,
            favoriteColor: .orange, favorites: [], translations: [:], translationColor: .gray
        )
        let index = ContinuousChunks.chunkIndexBySegment(for: chunks)
        let placement = ContinuousChunks.readingPlacement(
            for: ReadingHighlight(entryID: "e", anchors: [Self.anchored(.segment(2), 0, 11), Self.anchored(.segment(99), 0, 3)]),
            in: chunks, chunkIndexBySegment: index, sideBySide: false
        )
        let target = try #require(placement.target)
        #expect(placement.painted.count == 1)
        #expect(abs(target.span.lowerBound - 0.5) < 0.1)
        #expect(target.span.upperBound > target.span.lowerBound && target.span.upperBound <= 1)
    }

    @Test("a translation reading side by side marks the translation text through the per-segment offsets")
    func translationOffsets() throws {
        let segments = [
            TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello there."),
            TranscriptSegment(id: 1, start: 1, end: 2, text: "Good day."),
        ]
        let translations = [0: "Ciao a tutti.", 1: "  Buona giornata. Arrivederci.  "]
        let chunks = ContinuousChunks.build(
            segments: segments, useSpeakerColor: false, primaryText: .primary,
            favoriteColor: .orange, favorites: [], translations: translations, translationColor: .gray
        )
        let index = ContinuousChunks.chunkIndexBySegment(for: chunks)
        let second = (translations[1]! as NSString).range(of: "Arrivederci.")
        let anchors = [Self.anchored(.translation(segmentID: 1), second.location, second.length)]

        let sideBySide = ContinuousChunks.readingPlacement(
            for: ReadingHighlight(entryID: "e", anchors: anchors), in: chunks, chunkIndexBySegment: index, sideBySide: true
        )
        let painted = try #require(sideBySide.painted.first)
        #expect(painted.inTranslation)
        var translation = try #require(chunks[0].translation)
        ReadingHighlightStyle.paint(&translation, offsets: painted.offsets, wash: .red)
        let washed = translation.runs.filter { $0.backgroundColor != nil }.map { String(translation[$0.range].characters) }
        #expect(washed == ["Arrivederci."])

        let original = ContinuousChunks.readingPlacement(
            for: ReadingHighlight(entryID: "e", anchors: anchors), in: chunks, chunkIndexBySegment: index, sideBySide: false
        )
        #expect(original.painted == [.init(chunk: 0, offsets: 13..<22, inTranslation: false)])
    }

    @Test("the reading wash keeps body text above the AA floor in every preset, light and dark, also with Increase Contrast")
    func washContrast() {
        var checked = 0
        for preset in ThemePreset.allCases {
            guard
                let surface = SurfaceContrastTests.pair(preset.palette.surfaceElevated),
                let accent = SurfaceContrastTests.pair(preset.palette.highlight)
            else { continue }
            checked += 1
            for increased in [false, true] {
                let lightTint = ReadingHighlightStyle.tint(dark: false, increasedContrast: increased)
                let darkTint = ReadingHighlightStyle.tint(dark: true, increasedContrast: increased)
                let behindLight = surface.light.blended(toward: accent.light, amount: lightTint)
                let behindDark = surface.dark.blended(toward: accent.dark, amount: darkTint)
                let light = behindLight.blended(toward: RGBA(0, 0, 0), amount: 0.85).contrast(against: behindLight)
                let dark = behindDark.blended(toward: RGBA(1, 1, 1), amount: 0.85).contrast(against: behindDark)
                #expect(light >= 4.5, "\(preset.rawValue) light, increased \(increased): \(light)")
                #expect(dark >= 4.5, "\(preset.rawValue) dark, increased \(increased): \(dark)")
            }
        }
        #expect(checked > 0)
    }
}
