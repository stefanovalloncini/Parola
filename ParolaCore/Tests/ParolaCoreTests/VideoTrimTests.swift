import AVFoundation
import Foundation
import os
import ParolaTestSupport
import Testing
@testable import ParolaCore

@Suite("Cutting video files", .serialized)
struct VideoTrimTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-video-trim-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private struct Cut {
        let source: AudioTrim.Source
        let video: VideoTrim.Source
        let plan: TrimPlan
        let rendered: AudioTrim.Rendered
        let readout: TestVideo.Readout
    }

    private static func transcript(seconds: Double) -> Transcript {
        Transcript(
            segments: [TranscriptSegment(id: 0, start: 0.2, end: seconds - 0.2, text: "ciao")],
            language: "it", modelName: "m", durationSeconds: seconds
        )
    }

    private func source(_ name: String, _ spec: TestVideo.Spec) async throws -> AudioTrim.Source {
        let url = folder.appendingPathComponent(name)
        try await TestVideo.write(spec, to: url)
        return try await AudioTrim.check(media: url, transcript: Self.transcript(seconds: spec.seconds), duration: spec.seconds)
    }

    private func plan(_ source: AudioTrim.Source, removing ranges: [Range<Double>]) throws -> TrimPlan {
        let video = try #require(source.video)
        let asked = video.frames.onTicks(ranges, length: max(source.seconds, video.frames.seconds(video.frames.end)))
        return try #require(TrimPlan(removing: asked, duration: source.seconds, sampleRate: source.sampleRate))
    }

    private func cut(_ name: String, _ spec: TestVideo.Spec, removing ranges: [Range<Double>]) async throws -> Cut {
        let source = try await source(name, spec)
        let video = try #require(source.video)
        let plan = try plan(source, removing: ranges)
        let out = folder.appendingPathComponent("out-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let rendered = try await VideoTrim.render(source, plan: plan, into: out)
        return Cut(source: source, video: video, plan: plan, rendered: rendered, readout: try await TestVideo.read(rendered.url))
    }

    /// The frames that keep any part of their time, by number, each where the first moment of it that is kept lands.
    private func expected(_ cut: Cut) -> [TestVideo.Readout.Frame] {
        let frames = cut.video.frames
        var out: [TestVideo.Readout.Frame] = []
        for index in frames.starts.indices {
            let start = frames.seconds(frames.starts[index])
            let stop = frames.seconds(frames.starts[index] + frames.duration(of: index))
            let moments = [start] + cut.plan.removed.map(\.upperBound).filter { $0 > start && $0 < stop }
            guard let first = moments.first(where: { if case .kept = cut.plan.position(of: $0) { true } else { false } }) else { continue }
            out.append(TestVideo.Readout.Frame(number: index, seconds: cut.plan.time(of: first)))
        }
        return out
    }

    private func expectExact(_ cut: Cut, _ label: String) {
        let wanted = expected(cut)
        let shown = cut.readout.frames
        #expect(cut.readout.storedFrames == shown.count, "\(label): hidden samples")
        #expect(shown.map(\.number) == wanted.map(\.number), "\(label): frame numbers")
        let offsets = zip(shown, wanted).map { abs($0.seconds - $1.seconds) }
        #expect((offsets.max() ?? 0) < 1e-4, "\(label): frame times")
        let clicks = TestVideo.clickTimes(until: cut.source.seconds).compactMap { time -> Double? in
            guard case .kept(let mapped) = cut.plan.position(of: time) else { return nil }
            return mapped
        }
        #expect(cut.readout.clicks.count == clicks.count, "\(label): clicks")
        let drift = zip(cut.readout.clicks, clicks).map { abs($0 - $1) }
        #expect((drift.max() ?? 0) < 1e-3, "\(label): click times")
    }

    @Test("every kept frame shows its own number at the time the plan gives it, and every click lands where the plan puts it")
    func framesAndClicksLandExactly() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let ranges: [Range<Double>] = [0..<0.4, 1.0..<1.25, 2.31..<2.67, 3.5..<4]
        let h264 = try await cut("talk.mp4", TestVideo.Spec(seconds: 4), removing: ranges)
        expectExact(h264, "H.264 .mp4")
        #expect(h264.rendered.url.lastPathComponent == "audio.mp4")
        #expect(h264.readout.frames.first?.number == 12)
        var spec = TestVideo.Spec(seconds: 4)
        spec.codec = .hevc
        let hevc = try await cut("phone.mov", spec, removing: ranges)
        expectExact(hevc, "HEVC .mov")
        let format = try await AVURLAsset(url: hevc.rendered.url).loadTracks(withMediaType: .video).first?.load(.formatDescriptions).first
        #expect(format.map(CMFormatDescriptionGetMediaSubType) == kCMVideoCodecType_HEVC)
        #expect(abs(hevc.rendered.seconds - hevc.plan.keptDuration) < 1e-3)
    }

    @Test("at 29.97 frames a second the cuts land on frames exactly")
    func ntsc() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let cut = try await cut("ntsc.mp4", .ntsc(seconds: 4), removing: [1.0..<2.0, 3.0..<4.1])
        expectExact(cut, "29.97")
        let first = try #require(cut.plan.removed.first)
        #expect(abs(first.lowerBound - 1.0) < 1e-9 && abs(first.upperBound - 2.0) < 1e-9)
    }

    @Test("irregular frame times keep their rhythm")
    func irregularFrameTimes() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let ticks: [Int64] = [0, 20, 40, 80, 100, 160, 180, 200, 260, 280, 300, 320, 400, 420, 440, 460, 480, 500, 520, 560, 600,
                              620, 640, 700, 720, 740, 760, 800, 820, 840, 900, 920]
        let cut = try await cut("screen.mov", .times(ticks, timescale: 600), removing: [0.3..<0.5, 1.0..<1.2])
        expectExact(cut, "irregular")
        let gaps = zip(cut.readout.frames, cut.readout.frames.dropFirst()).map { Int((($1.seconds - $0.seconds) * 600).rounded()) }
        #expect(Array(gaps.prefix(8)) == [20, 20, 40, 20, 60, 20, 20, 80])
    }

    @Test("10-bit HLG HEVC comes out 10-bit with its colour tags")
    func hdrKeepsDepthAndTags() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 2)
        spec.codec = .hevc10HLG
        let cut = try await cut("hdr.mov", spec, removing: [0.5..<1.0])
        expectExact(cut, "HLG")
        let track = try #require(try await AVURLAsset(url: cut.rendered.url).loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let extensions = CMFormatDescriptionGetExtensions(format) as? [String: Any] ?? [:]
        #expect(extensions[kCMFormatDescriptionExtension_BitsPerComponent as String] as? Int == 10)
        #expect(extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String == AVVideoTransferFunction_ITU_R_2100_HLG)
        #expect(extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String == AVVideoColorPrimaries_ITU_R_2020)
    }

    @Test("the transform and the file's metadata are kept")
    func transformAndMetadata() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 2)
        spec.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 180, ty: 0)
        spec.title = "Riunione"
        let cut = try await cut("portrait.m4v", spec, removing: [0.5..<1.0])
        let asset = AVURLAsset(url: cut.rendered.url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.preferredTransform) == spec.transform)
        let titles = AVMetadataItem.metadataItems(from: try await asset.load(.metadata), filteredByIdentifier: .commonIdentifierTitle)
        let title = try await titles.first?.load(.stringValue)
        #expect(title == "Riunione")
    }

    @Test("a timecode moves on by the frames cut from the start, and goes when a cut is in the middle")
    func timecode() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 3)
        spec.timecodeStart = 108_000
        let ends = try await cut("camera.mov", spec, removing: [0..<1.0, 2.5..<3])
        #expect(await MediaTimecode.start(of: ends.rendered.url) == 3_601)
        let middle = try await cut("camera-middle.mov", spec, removing: [1.0..<1.5])
        #expect(await MediaTimecode.start(of: middle.rendered.url) == nil)
    }

    @Test("a stop during the render ends it and leaves nothing in the folder")
    func stopLeavesNothing() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await source("long.mp4", TestVideo.Spec(seconds: 4))
        let plan = try plan(source, removing: [1.0..<2.0])
        let out = folder.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let stop = AudioTrim.Stop()

        await #expect(throws: CancellationError.self) {
            _ = try await VideoTrim.render(source, plan: plan, into: out, stop: stop) { fraction in
                if fraction >= 0.5 { stop.stop() }
            }
        }

        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    }

    @Test("a frame that won't decode stops the render with nothing left behind")
    func damagedFrameIsRefused() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("damaged.mp4")
        try await TestVideo.write(TestVideo.Spec(seconds: 4), to: url)
        try await TestVideo.damageFrame(in: url, from: 45)
        let source = try await AudioTrim.check(media: url, transcript: Self.transcript(seconds: 4), duration: 4)
        let plan = try plan(source, removing: [0.5..<1.0])
        let out = folder.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        await #expect(throws: TrimRefusal.unreadablePicture) { _ = try await VideoTrim.render(source, plan: plan, into: out) }

        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    }

    @Test("cuts inside frames: a frame a cut starts in shows up to it, one a cut ends in shows from the join, and lengths add up")
    func cutsInsideFrames() throws {
        let frames = VideoFrames(timescale: 600, starts: [0, 600, 1_200, 1_800, 18_000, 18_600], end: 19_200)
        let plan = try #require(TrimPlan(removing: frames.onTicks([10..<20], length: 32), duration: 32, sampleRate: 48_000))
        let cuts = VideoTrim.cuts(of: frames, plan: plan)
        #expect(cuts.kept == [0, 1, 2, 3, 4, 5])
        #expect(cuts.starts == [0, 600, 1_200, 1_800, 12_000, 12_600])
        #expect(cuts.lengths == [600, 600, 600, 10_200, 600, 600])
        #expect(cuts.parts == [0..<19_200])
        #expect(cuts.end == 13_200)
        let across = try #require(TrimPlan(removing: frames.onTicks([2.5..<31], length: 32), duration: 32, sampleRate: 48_000))
        let joined = VideoTrim.cuts(of: frames, plan: across)
        #expect(joined.kept == [0, 1, 2, 5])
        #expect(joined.starts == [0, 600, 1_200, 1_500])
        #expect(joined.lengths == [600, 600, 300, 600])
        #expect(joined.parts == [0..<1_800, 18_600..<19_200])
        let twice = try #require(TrimPlan(removing: frames.onTicks([5..<8, 12..<20], length: 32), duration: 32, sampleRate: 48_000))
        let both = VideoTrim.cuts(of: frames, plan: twice)
        #expect(both.kept == [0, 1, 2, 3, 4, 5])
        #expect(both.lengths == [600, 600, 600, 9_600, 600, 600])
        #expect(both.starts == [0, 600, 1_200, 1_800, 11_400, 12_000])
    }

    @Test("a cut inside a frame that lasts 27 s keeps the still frame up to the cut and after it; sound and picture lose the same 10 s")
    func cutInsideALongFrame() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let cut = try await cut("slides.mov", .times([0, 600, 1_200, 1_800, 18_000, 18_600], timescale: 600), removing: [10..<20])
        expectExact(cut, "long frame")
        #expect(cut.readout.frames.map(\.number) == [0, 1, 2, 3, 4, 5])
        #expect(cut.readout.frames.map(\.seconds) == [0, 1, 2, 3, 20, 21])
        #expect(abs(cut.readout.soundSeconds - 22) < 0.01)
    }

    @Test("a cut from inside one long frame to inside the next keeps the parts of both that stay")
    func cutAcrossLongFrames() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let cut = try await cut("talk.mov", .times([0, 6_000, 30_000, 54_000], timescale: 600), removing: [40..<60])
        expectExact(cut, "across frames")
        #expect(cut.readout.frames.map(\.number) == [0, 1, 2, 3])
        #expect(cut.readout.frames.map(\.seconds) == [0, 10, 40, 70])
    }

    @Test("past the picture's end the sound is cut where asked and the picture is left whole")
    func cutPastThePicture() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 2)
        spec.soundEnd = 2.4
        let past = try await cut("past.mov", spec, removing: [2.1..<2.3])
        expectExact(past, "past the picture")
        #expect(past.readout.frames.count == 60)
        #expect(abs(past.readout.soundSeconds - 2.2) < 0.01)
        let across = try await cut("across.mov", spec, removing: [1.5..<2.2])
        expectExact(across, "across the picture's end")
        #expect(across.readout.frames.count == 45)
        #expect(abs(across.readout.soundSeconds - 1.7) < 0.01)
    }

    @Test("PCM sound in a .mov comes out as ALAC, every frame and click in place, and the sound keeps its language")
    func pcmSoundAndLanguage() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 3)
        spec.pcmSound = true
        spec.soundLanguage = "ita"
        let cut = try await cut("camera.mov", spec, removing: [1.0..<1.55])
        #expect(cut.source.output == .alac(bitDepth: 16))
        expectExact(cut, "PCM")
        let track = try #require(try await AVURLAsset(url: cut.rendered.url).loadTracks(withMediaType: .audio).first)
        let (formats, language) = try await track.load(.formatDescriptions, .languageCode)
        #expect(formats.first.map(CMFormatDescriptionGetMediaSubType) == kAudioFormatAppleLossless)
        #expect(language == "ita")
    }

    @Test("a movie written in fragments reads its whole sample table and trims exactly")
    func fragmentedMovie() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 4)
        spec.fragmentSeconds = 1
        let cut = try await cut("fragments.mp4", spec, removing: [1.2..<2.05])
        #expect(cut.video.frames.count == 120)
        expectExact(cut, "fragmented")
    }

    @Test("a frame cut down to one tick, at the end or in the middle, passes the render's own check and a second check of the output")
    func slivers() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let tick = Double(60 * 1_001 + 1) / 30_000
        for clock in [nil, 600] as [Int32?] {
            var spec = TestVideo.Spec.ntsc(seconds: 4)
            spec.movieTimescale = clock
            for (name, ranges) in [("end", [tick..<4.1]), ("start", [tick..<3.0]), ("join", [1.0..<tick])] {
                let cut = try await cut("sliver-\(name)-\(clock ?? 0).mov", spec, removing: ranges)
                expectExact(cut, "sliver \(name)")
                let again = try await AudioTrim.check(
                    media: cut.rendered.url, transcript: Self.transcript(seconds: cut.rendered.seconds), duration: cut.rendered.seconds
                )
                #expect(again.video?.frames.count == cut.readout.frames.count, "sliver \(name)")
            }
        }
    }

    @Test("44.1 kHz sound in a .mov on a 600 clock and an .mp4 on a 1000 clock is taken and trims exactly")
    func soundAt44k() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, clock) in [("phone.mov", Int32(600)), ("download.mp4", Int32(1_000))] {
            var spec = TestVideo.Spec(seconds: 3)
            spec.soundRate = 44_100
            spec.movieTimescale = clock
            let cut = try await cut(name, spec, removing: [1.0..<1.55])
            #expect(cut.source.sampleRate == 44_100)
            expectExact(cut, name)
        }
    }

    @Test("PCM sound 3.0101 s long, whose length isn't a whole tick of a 600 movie clock, is taken and trims exactly")
    func pcmOffTheMovieClock() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 3)
        spec.pcmSound = true
        spec.soundEnd = 3.0101
        spec.movieTimescale = 600
        let cut = try await cut("camera.mov", spec, removing: [1.0..<1.55])
        expectExact(cut, "PCM off the clock")
    }

    @Test("a frame an edit shows only part of, at the movie's start, is in the table and keeps its place in the trim")
    func headHiddenBehindAnEdit() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mov")
        try await TestVideo.write(.ntsc(seconds: 4), to: source)
        let asset = AVURLAsset(url: source)
        let composition = AVMutableComposition()
        let start = CMTime(value: 15_500, timescale: 30_000)
        try await composition.insertTimeRange(CMTimeRange(start: start, end: try await asset.load(.duration)), of: asset, at: .zero)
        let passed = folder.appendingPathComponent("passed.mov")
        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        try await session.export(to: passed, as: .mov)
        let shown = try await TestVideo.read(passed)
        let table = try #require(try await VideoFrames.load(passed))
        #expect(table.count == shown.frames.count)
        #expect(shown.frames.first?.number == 15)

        let seconds = try await AVURLAsset(url: passed).load(.duration).seconds
        let checked = try await AudioTrim.check(media: passed, transcript: Self.transcript(seconds: seconds), duration: seconds)
        let plan = try plan(checked, removing: [1.0..<1.5])
        let out = folder.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let rendered = try await VideoTrim.render(checked, plan: plan, into: out)
        let readout = try await TestVideo.read(rendered.url)
        let stops = shown.frames.dropFirst().map(\.seconds) + [seconds]
        let kept = zip(shown.frames, stops).filter { frame, stop in
            plan.kept.contains { $0.lowerBound < stop && frame.seconds < $0.upperBound }
        }
        #expect(readout.frames.map(\.number) == kept.map(\.0.number))
    }

    @Test("the sheet's preview, laid on the picture's ticks, shows at a join the frame the render writes there")
    func previewJoinShowsTheKeptFrame() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ntsc.mp4")
        try await TestVideo.write(.ntsc(seconds: 4), to: url)
        let frames = try #require(try await VideoFrames.load(url))
        let asset = AVURLAsset(url: url)
        let ranges = VideoTrim.playerRanges([0..<1.0, 2.002..<4.004], frames: frames)
        let composition = AVMutableComposition()
        var at = CMTime.zero
        for range in ranges {
            try await composition.insertTimeRange(range, of: asset, at: at)
            at = CMTimeAdd(at, range.duration)
        }
        let generator = AVAssetImageGenerator(asset: composition)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: try #require(ranges.first).duration).image
        #expect(TestVideo.number(in: image) == 60)
    }
}

