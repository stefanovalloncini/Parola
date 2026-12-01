import AppKit
import Foundation
import SwiftUI
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

private actor MeasureCalls {
    private(set) var count = 0
    private(set) var cancelled = 0

    func started() { count += 1 }
    func wasCancelled() { cancelled += 1 }
}

@MainActor
@Suite("Loudness bars in the media bar")
struct LoudnessBarsTests {
    nonisolated private static let peaks = LoudnessPeaks(levels: (0..<600).map { $0 % 50 < 20 ? 0 : 200 })

    private static func slowMeasure(_ calls: MeasureCalls, wait: Duration = .milliseconds(300), fails: Bool = false) -> EntryLoudness.Measure {
        { _, media in
            await calls.started()
            do {
                try await Task.sleep(for: wait)
            } catch {
                await calls.wasCancelled()
                return nil
            }
            guard !fails, let source = LoudnessSidecar.Source(media: media) else { return nil }
            return LoudnessSidecar.Measured(peaks: peaks, source: source)
        }
    }

    private static func entryMedia(_ label: String) throws -> (folder: URL, media: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-loudness-\(label)-\(UUID().uuidString)", isDirectory: true)
        let bundle = folder.appendingPathComponent("entry.parola", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let speech = TestAudio.sine(seconds: 1, hz: 220, amplitude: 0.4, sampleRate: 16_000)
        let gap = [Float](repeating: 0, count: 16_000)
        let media = try TestAudio.write(channels: [speech + gap + speech + gap + speech], sampleRate: 16_000, to: bundle.appendingPathComponent("audio.wav"))
        return (folder, media)
    }

    @Test("two windows asking for the same entry share one measurement")
    func oneMeasurementForTwoRequests() async throws {
        let (folder, media) = try Self.entryMedia("share")
        defer { try? FileManager.default.removeItem(at: folder) }
        let calls = MeasureCalls()
        let loudness = EntryLoudness(measure: Self.slowMeasure(calls))
        async let first = loudness.peaks(for: media)
        async let second = loudness.peaks(for: media)
        let results = await [first, second]
        #expect(results == [Self.peaks, Self.peaks])
        let count = await calls.count
        #expect(count == 1)
        let kept = await loudness.cached(for: media)
        #expect(kept == Self.peaks)
        _ = await loudness.peaks(for: media)
        let after = await calls.count
        #expect(after == 1, "a kept result is not measured again")
    }

    @Test("media outside an entry's bundle, or no media, gets nothing measured")
    func nothingWithoutAnEntry() async throws {
        let calls = MeasureCalls()
        let loudness = EntryLoudness(measure: Self.slowMeasure(calls))
        let loose = FileManager.default.temporaryDirectory.appendingPathComponent("loose-\(UUID().uuidString).wav")
        let result = await loudness.peaks(for: loose)
        #expect(result == nil)
        #expect(EntryLoudness.bundle(of: nil) == nil)
        #expect(EntryLoudness.bundle(of: loose) == nil)
        let count = await calls.count
        #expect(count == 0)
    }

    @Test("the measuring stops when the last window that waits for it goes away")
    func cancelledWithTheLastWaiter() async throws {
        let (folder, media) = try Self.entryMedia("cancel")
        defer { try? FileManager.default.removeItem(at: folder) }
        let calls = MeasureCalls()
        let loudness = EntryLoudness(measure: Self.slowMeasure(calls, wait: .seconds(30)))
        let one = Task { await loudness.peaks(for: media) }
        let two = Task { await loudness.peaks(for: media) }
        await waitUntil { await calls.count == 1 }
        one.cancel()
        await settle()
        let early = await calls.cancelled
        #expect(early == 0, "another window still waits")
        two.cancel()
        await waitUntil { await calls.cancelled == 1 }
        let results = await [one.value, two.value]
        #expect(results == [nil, nil])
        let kept = await loudness.cached(for: media)
        #expect(kept == nil)
    }

    @Test("media that could not be measured is asked once, not on every open, until the file changes")
    func failureAskedOnce() async throws {
        let (folder, media) = try Self.entryMedia("fails")
        defer { try? FileManager.default.removeItem(at: folder) }
        let calls = MeasureCalls()
        let loudness = EntryLoudness(measure: Self.slowMeasure(calls, wait: .milliseconds(10), fails: true))
        let first = await loudness.peaks(for: media)
        let second = await loudness.peaks(for: media)
        #expect(first == nil && second == nil)
        let count = await calls.count
        #expect(count == 1)
        try TestAudio.write(channels: [TestAudio.sine(seconds: 2, hz: 220, amplitude: 0.4, sampleRate: 16_000)], sampleRate: 16_000, to: media)
        _ = await loudness.peaks(for: media)
        let afterChange = await calls.count
        #expect(afterChange == 2, "a changed file gets a new try")
    }

    @Test("the entry's bars arrive once, and ticks that move the playhead redraw neither layer")
    func barsStayPutOnTicks() async throws {
        let (folder, media) = try Self.entryMedia("ticks")
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("loudness-ticks"))
        let playback = TranscriptPlayback()
        playback.install(url: media)
        defer { playback.tearDown() }
        playback.durationSeconds = 60
        BodyProbe.reset(for: model)
        let hosted = HostedWindow(
            VStack(spacing: 0) { MediaBar(playback: playback); Spacer() }.environment(model),
            width: 900, height: 160
        )
        defer { hosted.close() }
        let arrived = await waitUntil { BodyProbe.counts(for: model)["LoudnessBars", default: 0] >= 1 }
        #expect(arrived)
        #expect(FileManager.default.fileExists(atPath: media.deletingLastPathComponent().appendingPathComponent(LoudnessSidecar.fileName).path))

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
        #expect(counts["LoudnessBars", default: 0] == 0, "\(counts)")

        playback.durationSeconds = 61
        for _ in 0..<4 { ToolbarSweepTests.pump(0.05) }
        #expect(BodyProbe.counts(for: model)["LoudnessBars", default: 0] >= 1, "the bars are still there and redraw for a new length")
    }

    @Test("the bar layers compare equal across playhead moves")
    func barViewsAreEquatable() {
        let heights = [0, 0.5, 1]
        #expect(LoudnessBars(heights: heights, gaps: [], inset: 7, tallest: 18, color: .gray) == LoudnessBars(heights: heights, gaps: [], inset: 7, tallest: 18, color: .gray))
        #expect(LoudnessBars(heights: heights, gaps: [], inset: 7, tallest: 18, color: .gray) != LoudnessBars(heights: [0, 1, 1], gaps: [], inset: 7, tallest: 18, color: .gray))
        #expect(LoudnessBars.barHeight(0, tallest: 18) == LoudnessBars.dot)
        #expect(LoudnessBars.barHeight(1, tallest: 18) == 18)
    }

    @Test("the mini player's compact track keeps its hairline")
    func compactHasNoBars() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("loudness-compact"))
        let playback = TranscriptPlayback()
        playback.durationSeconds = 60
        BodyProbe.reset(for: model)
        let hosted = HostedWindow(
            PlaybackProgressView(playback: playback, scrubbingTo: .constant(nil), style: .compact, loudness: Self.peaks)
                .frame(width: 300)
                .environment(model),
            width: 400, height: 60
        )
        defer { hosted.close() }
        ToolbarSweepTests.pump(0.1)
        #expect(BodyProbe.counts(for: model)["LoudnessBars", default: 0] == 0)
    }
}
