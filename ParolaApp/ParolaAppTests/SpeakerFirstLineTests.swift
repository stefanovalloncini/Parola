import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Play a speaker's first line")
struct SpeakerFirstLineTests {
    private static func line(_ id: Int, _ start: Double, _ end: Double, _ speaker: String) -> TranscriptSegment {
        TranscriptSegment(id: id, start: start, end: end, text: "line \(id)", speaker: speaker)
    }

    private static let lines = [
        line(0, 0, 1.2, "Speaker 1"),
        line(1, 1.5, 2.5, "Speaker 2"),
        line(2, 3, 6, "Speaker 1"),
        line(3, 7, 8, "Speaker 2"),
        line(4, 9, 15, "Speaker 1"),
    ]

    @Test("each speaker plays their first line of about two seconds, or their first line when none is that long")
    func firstLongLineOrFirstLine() {
        let chosen = SpeakerFirstLine.lines(in: Self.lines)
        #expect(chosen["Speaker 1"]?.id == 2)
        #expect(chosen["Speaker 2"]?.id == 1)
        #expect(chosen["Speaker 3"] == nil)
    }

    private func makePlayback() -> (TranscriptPlayback, AVPlayer) {
        let playback = TranscriptPlayback()
        let player = AVPlayer()
        playback.player = player
        playback.durationSeconds = 20
        playback.segments = Self.lines
        return (playback, player)
    }

    @Test("a line plays from its start with the transcript on it, and the player stops at its end")
    func lineStopsAtItsEnd() {
        let (playback, player) = makePlayback()

        playback.playLine(Self.lines[2])

        #expect(playback.currentTime == 3)
        #expect(playback.currentSegmentID == 2)
        #expect(playback.playingLine == 2)
        #expect(player.rate > 0)

        playback.tick(to: 5)
        #expect(player.rate > 0)
        playback.tick(to: 6.1)
        #expect(player.rate == 0)
        #expect(playback.playingLine == nil)
    }

    @Test("one line at a time, and any other move of the transport lets it play on")
    func oneLineAtATime() {
        let (playback, player) = makePlayback()

        playback.playLine(Self.lines[2])
        playback.playLine(Self.lines[1])
        #expect(playback.playingLine == 1)
        playback.tick(to: 2.6)
        #expect(player.rate == 0)

        playback.playLine(Self.lines[2])
        playback.seekAndPlay(seconds: 9)
        #expect(playback.playingLine == nil)
        playback.tick(to: 10)
        #expect(player.rate > 0)

        playback.playLine(Self.lines[4])
        playback.stopLine()
        #expect(player.rate == 0)
        #expect(playback.playingLine == nil)
    }

    private func makeModel(withAudio: Bool) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("first-line"))
        model.transcript = Transcript(segments: Self.lines, language: "en", modelName: "stub", durationSeconds: 20)
        model.playback.segments = Self.lines
        if withAudio { model.player = AVPlayer() }
        return model
    }

    @Test("a speaker row offers their first line when the entry has audio, and plays it on the entry's player")
    func rowPlaysTheFirstLine() throws {
        let model = makeModel(withAudio: true)
        let row = SpeakerPersonRow(label: "Speaker 1", segmentCount: 3, firstLine: Self.lines[2])
            .padding(.horizontal, DS.Spacing.regular)
            .environment(model)
        let hosted = HostedWindow(row, width: MainWindowLayout.inspectorWidth, height: 60)
        defer { hosted.close() }

        let button = HostedAccessibility.elements(in: hosted.host)
            .first { $0.identifier?.hasSuffix("Inspector.Button.PlayFirstLine") == true }
        #expect(button?.name == "Play the first line of Speaker 1")
        #expect(HostedAccessibility.press(endingWith: "Inspector.Button.PlayFirstLine", in: hosted.host))
        #expect(model.playback.playingLine == 2)
        #expect(model.currentSegmentID == 2)
    }

    @Test("no play control when the entry has no audio")
    func noControlWithoutAudio() {
        let model = makeModel(withAudio: false)
        let row = SpeakerPersonRow(label: "Speaker 1", segmentCount: 3, firstLine: Self.lines[2])
            .padding(.horizontal, DS.Spacing.regular)
            .environment(model)
        let hosted = HostedWindow(row, width: MainWindowLayout.inspectorWidth, height: 60)
        defer { hosted.close() }

        let button = HostedAccessibility.elements(in: hosted.host)
            .first { $0.identifier?.hasSuffix("Inspector.Button.PlayFirstLine") == true }
        #expect(button == nil)
    }
}
