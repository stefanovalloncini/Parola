import AppKit
import Foundation
import SwiftUI
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

/// A press and a release at `point` (window coordinates), each sent to the window the way AppKit hands it on.
@MainActor
private func click(at point: NSPoint, in window: NSWindow) {
    func event(_ type: NSEvent.EventType) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )
    }
    guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
    window.sendEvent(down)
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    window.sendEvent(up)
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}

@MainActor
@Suite("Who speaks when, on the scrubber")
struct SpeakerBandTests {
    nonisolated private static func line(_ id: Int, _ start: Double, _ end: Double, _ speaker: String?, _ text: String = "words") -> TranscriptSegment {
        TranscriptSegment(id: id, start: start, end: end, text: text, speaker: speaker)
    }

    nonisolated private static let twoSpeakers = [line(0, 0, 20, "Anna"), line(1, 21, 40, "Bruno"), line(2, 41, 60, "Anna")]

    @Test("the playback works the spans out when its segments change, and a tick leaves them alone")
    func spansFollowTheSegments() {
        let playback = TranscriptPlayback()
        playback.segments = Self.twoSpeakers
        #expect(playback.speakerSpans.map(\.speaker) == ["Anna", "Bruno", "Anna"])
        let before = playback.speakerSpans
        for step in 1...10 { playback.currentTime = Double(step) * 0.2 }
        #expect(playback.speakerSpans == before)
        playback.segments = Transcript(segments: Self.twoSpeakers, language: "en", modelName: "tiny")
            .renamingSpeaker("Bruno", to: "Carla").segments
        #expect(playback.speakerSpans.map(\.speaker) == ["Anna", "Carla", "Anna"])
        playback.segments = [Self.line(0, 0, 20, "Anna"), Self.line(1, 21, 40, nil)]
        #expect(playback.speakerSpans.isEmpty)
    }

    @Test("ticks that move the playhead neither rebuild nor redraw the band, and a rename redraws it")
    func bandHoldsStillOnTicks() async {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("speaker-band-ticks"))
        let playback = TranscriptPlayback()
        playback.durationSeconds = 60
        playback.segments = Self.twoSpeakers
        BodyProbe.reset(for: model)
        let hosted = HostedWindow(
            VStack(spacing: 0) { MediaBar(playback: playback, speakerHost: .main(model)); Spacer() }.environment(model),
            width: 900, height: 160
        )
        defer { hosted.close() }
        let drawn = await waitUntil { BodyProbe.counts(for: model)["SpeakerBand", default: 0] >= 1 }
        #expect(drawn)

        playback.isPlaying = true
        playback.currentTime = 1
        for _ in 0..<4 { ToolbarSweepTests.pump(0.05) }
        BodyProbe.reset(for: model)
        for step in 1...10 {
            playback.currentTime = 1 + Double(step) * 0.2
            ToolbarSweepTests.pump(0.05)
        }
        playback.isPlaying = false
        let counts = BodyProbe.counts(for: model)
        #expect(counts["ScrubberTrack", default: 0] >= 10, "every tick reached the scrubber: \(counts)")
        #expect(counts["SpeakerBand", default: 0] == 0, "\(counts)")

        playback.segments = Transcript(segments: Self.twoSpeakers, language: "en", modelName: "tiny")
            .renamingSpeaker("Bruno", to: "Carla").segments
        for _ in 0..<4 { ToolbarSweepTests.pump(0.05) }
        #expect(BodyProbe.counts(for: model)["SpeakerBand", default: 0] >= 1, "the band is still there and redraws for a rename")
    }

    @Test("one speaker leaves the band out and the scrubber at its usual height")
    func noBandForOneSpeaker() throws {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("speaker-band-one"))
        let playback = TranscriptPlayback()
        playback.durationSeconds = 60
        playback.segments = [Self.line(0, 0, 20, "Anna"), Self.line(1, 21, 40, "Anna")]
        BodyProbe.reset(for: model)
        let hosted = HostedWindow(
            VStack(spacing: 0) { MediaBar(playback: playback, speakerHost: .main(model)); Spacer() }.environment(model),
            width: 900, height: 160
        )
        defer { hosted.close() }
        ToolbarSweepTests.pump(0.1)
        #expect(BodyProbe.counts(for: model)["SpeakerBand", default: 0] == 0)
        let scrubber = try #require(
            HostedAccessibility.elements(in: hosted.host).first { $0.identifier?.hasSuffix("transcript.player.scrub") == true }
        )
        #expect(abs(scrubber.frame.height - ScrubberTrack.Style.band.hitHeight) < 0.5)
    }

    @Test("a click on the band seeks as one on the track does, and a find tick under it still picks its match")
    func clickOnTheBand() throws {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("speaker-band-click"))
        let playback = TranscriptPlayback()
        playback.durationSeconds = 100
        playback.segments = [Self.line(0, 0, 40, "Anna"), Self.line(1, 40, 100, "Bruno")]
        let find = TranscriptFinder()
        find.transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 20, end: 21, text: "budget"),
                TranscriptSegment(id: 1, start: 70, end: 71, text: "budget"),
            ],
            language: "en", modelName: "tiny"
        )
        find.isOpen = true
        find.query = "budget"
        find.rescanNow()
        let hosted = HostedWindow(
            VStack(spacing: 0) { MediaBar(playback: playback, find: find, speakerHost: .main(model)); Spacer() }.environment(model),
            width: 900, height: 160
        )
        defer { hosted.close() }
        let scrubber = try #require(
            HostedAccessibility.elements(in: hosted.host).first { $0.identifier?.hasSuffix("transcript.player.scrub") == true }
        )
        let track = hosted.window.convertFromScreen(scrubber.frame)
        let style = ScrubberTrack.Style.band
        #expect(abs(track.height - style.height(showsSpeakers: true)) < 0.5)
        let inset = style.travelInset
        let bandMiddle = track.maxY - (track.height / 2 + style.speakerBandDrop)

        let bandX = track.minX + ScrubberTrack.knobCentre(ratio: 0.45, width: track.width, inset: inset)
        click(at: NSPoint(x: bandX, y: bandMiddle), in: hosted.window)
        #expect(abs(playback.currentTime - 45) < 1)
        #expect(find.currentMatchIndex == 0)

        let tickX = track.minX + ScrubberTrack.knobCentre(ratio: 0.7, width: track.width, inset: inset)
        click(at: NSPoint(x: tickX, y: track.minY - 4), in: hosted.window)
        #expect(find.currentMatchIndex == 1)
        #expect(abs(playback.currentTime - 45) < 1)
    }

    @Test("the bubble names whom the band shows, with their own words where two people talk at once")
    func bubbleNamesTheSpeaker() {
        let segments = [Self.line(0, 0, 10, "Anna", "first"), Self.line(1, 10.5, 20, "Anna", "second"), Self.line(2, 12, 14, "Bruno", "yes")]
        let spans = SpeakerTimeline.spans(of: segments)
        let inPause = ScrubberHover(time: 10.2, chapters: [], segments: segments, speakers: spans)
        #expect(inPause.words == nil)
        #expect(inPause.talking == "Anna")
        let overOwnWords = ScrubberHover(time: 5, chapters: [], segments: segments, speakers: spans)
        #expect(overOwnWords.speaker == "Anna")
        #expect(overOwnWords.talking == nil)
        let overlap = ScrubberHover(time: 13, chapters: [], segments: segments, speakers: spans)
        #expect(overlap.speaker == "Bruno")
        #expect(overlap.words == "yes")
        #expect(overlap.talking == nil)
        let withoutBand = ScrubberHover(time: 10.2, chapters: [], segments: segments)
        #expect(withoutBand.talking == nil)
    }

    @Test("the filter dims the band only while the cards it narrows are on screen")
    func filterInEffect() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("speaker-band-filter"))
        model.selectedEntryID = "entry"
        model.transcript = Transcript(segments: Self.twoSpeakers, language: "en", modelName: "tiny")
        let host = TranscriptHost.main(model)
        #expect(host.filteredSpeakers(displayMode: .segments) == nil)
        host.speakerFilter = .speaker("Anna")
        #expect(host.filteredSpeakers(displayMode: .segments) == ["Anna"])
        #expect(host.filteredSpeakers(displayMode: .transcript) == nil)
        model.transcriptPaneMode = .summary
        #expect(host.filteredSpeakers(displayMode: .segments) == nil)

        let paint = SpeakerBandPaint(colorIndices: ["Anna": 0, "Bruno": 1], shown: ["Anna"])
        #expect(!paint.isDimmed("Anna"))
        #expect(paint.isDimmed("Bruno"))
        #expect(!SpeakerBandPaint().isDimmed("Bruno"))
    }

    @Test("each speaker's span wears the colour that speaker has everywhere else")
    func sameColours() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("speaker-band-colours"))
        model.transcript = Transcript(segments: Self.twoSpeakers, language: "en", modelName: "tiny")
        let paint = SpeakerBandPaint(host: .main(model), displayMode: .segments)
        #expect(paint.color(for: "Anna") == model.peopleController.speakerColor(for: "Anna"))
        #expect(paint.color(for: "Bruno") == model.peopleController.speakerColor(for: "Bruno"))
        #expect(paint.color(for: "Anna") != paint.color(for: "Bruno"))
    }

    @Test("two speakers' spans that touch keep a seam between them, and the band compares equal across playhead moves")
    func seamsAndEquality() {
        let spans = [SpeakerSpan(speaker: "Anna", start: 0, end: 50), SpeakerSpan(speaker: "Bruno", start: 50, end: 100)]
        let edges = SpeakerBand.edges(spans, duration: 100, width: 214, inset: 7)
        #expect(edges.count == 2)
        #expect(edges[1].lowerBound - edges[0].upperBound >= SpeakerBandGeometry.seam - 1e-9)
        #expect(edges[0].lowerBound == 7)
        #expect(edges[1].upperBound == 207)
        let narrow = [SpeakerSpan(speaker: "Anna", start: 0, end: 1), SpeakerSpan(speaker: "Bruno", start: 1, end: 2)]
        let touching = SpeakerBand.edges(narrow, duration: 100, width: 214, inset: 7)
        #expect(touching[0].upperBound == touching[1].lowerBound, "a span two points wide keeps its width")
        let band = SpeakerBand(spans: spans, duration: 100, width: 214, inset: 7, paint: SpeakerBandPaint(), increasedContrast: false)
        #expect(band == SpeakerBand(spans: spans, duration: 100, width: 214, inset: 7, paint: SpeakerBandPaint(), increasedContrast: false))
        #expect(band != SpeakerBand(spans: spans, duration: 100, width: 214, inset: 7, paint: SpeakerBandPaint(shown: ["Anna"]), increasedContrast: false))
    }

    @Test("the mini player's band sits under its track inside the scrubber's usual height")
    func compactBandFits() {
        let style = ScrubberTrack.Style.compact
        #expect(style.height(showsSpeakers: true) == style.hitHeight)
        let middle = style.hitHeight / 2 + style.speakerBandDrop
        #expect(middle - style.speakerBandHeight / 2 >= style.hitHeight / 2 + style.track / 2)
        #expect(middle + style.speakerBandHeight / 2 <= style.hitHeight)
    }
}
