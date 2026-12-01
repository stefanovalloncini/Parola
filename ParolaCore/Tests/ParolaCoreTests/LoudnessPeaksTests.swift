import AVFoundation
import Foundation
import ParolaTestSupport
import Testing
@testable import ParolaCore

@Suite("Loudness peaks", .tags(.fileSystem))
struct LoudnessPeaksTests {
    private static let rate = 16_000.0

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-loudness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func silence(_ seconds: Double) -> [Float] {
        Array(repeating: 0, count: Int(seconds * Self.rate))
    }

    private func tone(_ seconds: Double, amplitude: Float) -> [Float] {
        TestAudio.sine(seconds: seconds, hz: 440, amplitude: amplitude, sampleRate: Self.rate)
    }

    private func decibels(_ level: UInt8) -> Double {
        LoudnessPeaks.decibels(level: level)
    }

    @Test("a second of silence, a loud burst and a quiet stretch read as ten levels each, at their own loudness")
    func measuresBursts() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try TestAudio.write(
            channels: [silence(1) + tone(1, amplitude: 0.5) + tone(1, amplitude: 0.01)],
            sampleRate: Self.rate,
            to: dir.appendingPathComponent("bursts.wav")
        )
        let peaks = try await LoudnessPeaks.measure(url)
        #expect(abs(peaks.levels.count - 30) <= 1)
        #expect(peaks.levels[1..<9].allSatisfy { $0 == 0 })
        #expect(peaks.levels[11..<19].allSatisfy { abs(decibels($0) - (-9)) < 1.5 })
        #expect(peaks.levels[21..<29].allSatisfy { abs(decibels($0) - (-43)) < 1.5 })
    }

    @Test("stereo mixes down: a sound on one side alone still reads, and silence on both stays silent")
    func mixesStereo() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try TestAudio.write(
            channels: [silence(1) + silence(1), silence(1) + tone(1, amplitude: 0.5)],
            sampleRate: Self.rate,
            to: dir.appendingPathComponent("stereo.wav")
        )
        let peaks = try await LoudnessPeaks.measure(url)
        #expect(peaks.levels[1..<9].allSatisfy { $0 == 0 })
        #expect(peaks.levels[11..<19].allSatisfy { decibels($0) > -20 && decibels($0) < -7 })
    }

    @Test("a video container's sound is measured too")
    func measuresVideo() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let video = dir.appendingPathComponent("picture.mp4")
        try await LoudnessTestMedia.writeBlackVideo(to: video, seconds: 2)
        let audio = try TestAudio.write(
            channels: [silence(1) + tone(1, amplitude: 0.5)],
            sampleRate: Self.rate,
            to: dir.appendingPathComponent("sound.wav")
        )
        let movie = dir.appendingPathComponent("movie.mov")
        try await LoudnessTestMedia.combine(video: video, audio: audio, into: movie)
        let peaks = try await LoudnessPeaks.measure(movie)
        #expect(abs(peaks.levels.count - 20) <= 1)
        #expect(peaks.levels[1..<9].allSatisfy { $0 == 0 })
        #expect(peaks.levels[11..<19].allSatisfy { abs(decibels($0) - (-9)) < 2 })
    }

    @Test("a file with no sound in it gives no peaks")
    func noAudioTrack() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let video = dir.appendingPathComponent("silent-picture.mp4")
        try await LoudnessTestMedia.writeBlackVideo(to: video, seconds: 1)
        await #expect(throws: (any Error).self) { try await LoudnessPeaks.measure(video) }
        let junk = dir.appendingPathComponent("junk.m4a")
        try Data("not audio".utf8).write(to: junk)
        await #expect(throws: (any Error).self) { try await LoudnessPeaks.measure(junk) }
    }

    @Test("each bar is the mean of its slice, a third of its tallest value at least: half silence draws half as tall, all silence a dot")
    func barsTakeTheMean() {
        let talk = [Double](repeating: 0.8, count: 10)
        let half = [Double](repeating: 0.8, count: 5) + [Double](repeating: 0, count: 5)
        let bars = LoudnessPeaks.sliceHeights(talk + half + [Double](repeating: 0, count: 10), duration: 3, count: 3)
        #expect(abs(bars[0] - 0.8) < 1e-9)
        #expect(abs(bars[1] - 0.4) < 1e-9)
        #expect(bars[2] == 0)
        let remark = LoudnessPeaks.sliceHeights([0.9] + [Double](repeating: 0, count: 99), duration: 10, count: 1)
        #expect(abs(remark[0] - 0.3) < 1e-9, "a short remark in a long silence stays a third as tall as it is loud")
        let values = [0.1, 0.9, 0.3, 0.4, 0, 0, 0.7, 0.2, 0.2, 0.8]
        #expect(LoudnessPeaks.sliceHeights(values, duration: 1, count: 10) == values)
        #expect(LoudnessPeaks.sliceHeights(values, duration: 1, count: 20).enumerated().allSatisfy { $0.element == values[$0.offset / 2] })
        #expect(LoudnessPeaks.sliceHeights(values, duration: 2, count: 4).suffix(2) == [0, 0], "time past the values is silence")
        #expect(LoudnessPeaks.sliceHeights([], duration: 1, count: 3) == [0, 0, 0])
        #expect(LoudnessPeaks.sliceHeights(values, duration: 1, count: 0).isEmpty)
        #expect(LoudnessPeaks.sliceHeights(values, duration: 0, count: 3) == [0, 0, 0])
        #expect(LoudnessPeaks.sliceHeights(values, duration: .infinity, count: 3) == [0, 0, 0])
        let absurd = LoudnessPeaks.sliceHeights(values, duration: 1e300, count: 3)
        #expect(abs(absurd[0] - 0.36) < 1e-9 && absurd[1] == 0 && absurd[2] == 0, "an absurd length does not trap")
    }

    @Test("silence is a dot, one cough does not flatten loud speech, and quiet speech still has a shape")
    func scale() {
        let level = LoudnessPeaks.level(decibels:)
        let silent = LoudnessPeaks(levels: Array(repeating: 0, count: 100))
        #expect(silent.barHeights(count: 10, duration: 10).allSatisfy { $0 == 0 })

        let loud = LoudnessPeaks(levels: (0..<200).map { $0 == 50 ? level(0) : ($0 % 2 == 0 ? level(-20) : level(-30)) })
        let loudBars = loud.barHeights(count: 200, duration: 20)
        #expect(loudBars[50] == 1)
        #expect(loudBars[0] > 0.9, "\(loudBars[0])")
        #expect(loudBars[1] > 0.6 && loudBars[1] < loudBars[0], "\(loudBars[1])")

        let quiet = LoudnessPeaks(levels: (0..<200).map { $0 < 100 ? level(-80) : ($0 % 2 == 0 ? level(-45) : level(-52)) })
        let quietBars = quiet.barHeights(count: 200, duration: 20)
        #expect(quietBars[0..<100].allSatisfy { $0 == 0 }, "room tone under quiet speech reads as silence")
        #expect(quietBars[100] > 0.9, "\(quietBars[100])")
        #expect(quietBars[101] > 0.5 && quietBars[101] < quietBars[100], "\(quietBars[101])")
    }

    @Test("the sidecar round-trips and stays small: under 40 KB for an hour")
    func roundTrip() throws {
        let peaks = LoudnessPeaks(levels: (0..<36_000).map { UInt8($0 % 241) })
        let source = LoudnessSidecar.Source(bytes: 123_456, modifiedMilliseconds: 1_700_000_000_123)
        let data = LoudnessSidecar.encode(peaks, source: source)
        #expect(data.count < 40_000)
        #expect(LoudnessSidecar.decode(data, source: source) == peaks)
        #expect(LoudnessSidecar.decode(Data(), source: source) == nil)
        #expect(LoudnessSidecar.decode(data.prefix(data.count - 1), source: source) == nil, "truncated")
        #expect(LoudnessSidecar.decode(data + Data([0]), source: source) == nil, "trailing bytes")
        #expect(LoudnessSidecar.decode(Data("garbage that is long enough to fill a header".utf8), source: source) == nil)
        var future = data
        future[4] = 99
        #expect(LoudnessSidecar.decode(future, source: source) == nil, "unknown version")
        #expect(LoudnessSidecar.decode(data, source: LoudnessSidecar.Source(bytes: 123_457, modifiedMilliseconds: 1_700_000_000_123)) == nil)
        #expect(LoudnessSidecar.decode(data, source: LoudnessSidecar.Source(bytes: 123_456, modifiedMilliseconds: 1_700_000_000_124)) == nil)
    }

    @Test("worked out once and kept in the bundle; a changed or damaged file is measured again")
    func keptInTheBundle() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = dir.appendingPathComponent("entry.parola", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let media = try TestAudio.write(channels: [tone(1, amplitude: 0.5)], sampleRate: Self.rate, to: bundle.appendingPathComponent("audio.wav"))
        let sidecar = bundle.appendingPathComponent(LoudnessSidecar.fileName)

        #expect(LoudnessSidecar.read(bundle: bundle, media: media) == nil)
        let first = try #require(await LoudnessSidecar.loadOrMeasure(bundle: bundle, media: media)).peaks
        #expect(FileManager.default.fileExists(atPath: sidecar.path))
        #expect(LoudnessSidecar.read(bundle: bundle, media: media) == first)

        try Data([1, 2, 3]).write(to: sidecar)
        #expect(LoudnessSidecar.read(bundle: bundle, media: media) == nil)
        let again = await LoudnessSidecar.loadOrMeasure(bundle: bundle, media: media)?.peaks
        #expect(again == first)

        try TestAudio.write(channels: [silence(2)], sampleRate: Self.rate, to: media)
        #expect(LoudnessSidecar.read(bundle: bundle, media: media) == nil, "the audio under it changed")
        let changed = try #require(await LoudnessSidecar.loadOrMeasure(bundle: bundle, media: media)).peaks
        #expect(changed.levels.allSatisfy { $0 == 0 })
        #expect(abs(changed.levels.count - 20) <= 1)
    }

    @Test("a read that never returns is abandoned at the deadline, told to stop, and the caller gets a timeout")
    func abandonsAStuckRead() async throws {
        let release = DispatchSemaphore(value: 0)
        let seen = LoudnessPeaks.StopFlag()
        let start = ContinuousClock.now
        var timedOut = false
        do {
            _ = try await LoudnessPeaks.bounded(deadline: .milliseconds(200)) { stop in
                release.wait()
                if stop.isStopped { seen.stop() }
                return 1
            }
        } catch LoudnessPeaks.MeasureError.timedOut {
            timedOut = true
        }
        let waited = ContinuousClock.now - start
        release.signal()
        #expect(waited < .seconds(5))
        #expect(timedOut)
        let stopped = await waitForStop(seen)
        #expect(stopped, "the abandoned read sees the stop at its next buffer")
    }

    private func waitForStop(_ flag: LoudnessPeaks.StopFlag) async -> Bool {
        for _ in 0..<200 where !flag.isStopped { try? await Task.sleep(for: .milliseconds(10)) }
        return flag.isStopped
    }

    @Test("a result for audio that changed while it was measured is dropped and not saved")
    func dropsAResultForReplacedAudio() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = dir.appendingPathComponent("entry.parola", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let media = try TestAudio.write(channels: [tone(1, amplitude: 0.5)], sampleRate: Self.rate, to: bundle.appendingPathComponent("audio.wav"))
        let replacement = [silence(1) + tone(1, amplitude: 0.5)]
        let result = await LoudnessSidecar.loadOrMeasure(bundle: bundle, media: media) { url in
            let peaks = try await LoudnessPeaks.measure(url)
            try TestAudio.write(channels: replacement, sampleRate: Self.rate, to: url)
            return peaks
        }
        #expect(result == nil)
        #expect(!FileManager.default.fileExists(atPath: bundle.appendingPathComponent(LoudnessSidecar.fileName).path))
        let fresh = try #require(await LoudnessSidecar.loadOrMeasure(bundle: bundle, media: media))
        #expect(fresh.peaks.levels.prefix(9).allSatisfy { $0 == 0 })
    }

    @Test("a bundle with the sidecar reads, plays its own audio and copies into another library like any other")
    func bundleKeepsWorking() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let audio = try TestAudio.write(channels: [tone(1, amplitude: 0.5)], sampleRate: Self.rate, to: dir.appendingPathComponent("take.wav"))
        let first = dir.appendingPathComponent("one", isDirectory: true)
        let second = dir.appendingPathComponent("two", isDirectory: true)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let store = LibraryStore(storeAt: first, extraIndexer: nil, seams: LibraryStore.TestSeams())
        let entry = try await store.add(
            transcript: Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "hi")], language: "en", modelName: "tiny"),
            audioSource: audio
        )
        let media = try #require(ParolaDocument.audioURL(in: entry.bundleURL, manifest: entry.manifest))
        _ = await LoudnessSidecar.loadOrMeasure(bundle: entry.bundleURL, media: media)
        try ParolaDocument.updateManifest(at: entry.bundleURL) { $0.audioFilename = nil }
        let document = try ParolaDocument.read(at: entry.bundleURL)
        #expect(document.audioURL?.lastPathComponent == media.lastPathComponent)

        let other = LibraryStore(storeAt: second, extraIndexer: nil, seams: LibraryStore.TestSeams())
        let copy = try await other.adopt(parolaBundle: entry.bundleURL)
        #expect(FileManager.default.fileExists(atPath: copy.bundleURL.appendingPathComponent(LoudnessSidecar.fileName).path))
        #expect(try ParolaDocument.read(at: copy.bundleURL).audioURL != nil)
    }
}

enum LoudnessTestMedia {
    static func writeBlackVideo(to url: URL, seconds: Double, fps: Int32 = 10) async throws {
        let side = 64
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: side, AVVideoHeightKey: side,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
            kCVPixelBufferWidthKey as String: side,
            kCVPixelBufferHeightKey as String: side,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<Int(seconds * Double(fps)) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            guard let pool = adaptor.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            guard let buffer = made else { continue }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) { memset(base, 0, CVPixelBufferGetBytesPerRow(buffer) * side) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    static func combine(video: URL, audio: URL, into movie: URL) async throws {
        let composition = AVMutableComposition()
        let picture = AVURLAsset(url: video)
        let sound = AVURLAsset(url: audio)
        let length = try await sound.load(.duration)
        let range = CMTimeRange(start: .zero, duration: length)
        if let track = try await picture.loadTracks(withMediaType: .video).first,
           let target = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try target.insertTimeRange(CMTimeRange(start: .zero, duration: min(length, try await picture.load(.duration))), of: track, at: .zero)
        }
        guard let track = try await sound.loadTracks(withMediaType: .audio).first,
              let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
              let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetMediumQuality)
        else { throw CocoaError(.fileWriteUnknown) }
        try target.insertTimeRange(range, of: track, at: .zero)
        try await session.export(to: movie, as: .mov)
    }
}
