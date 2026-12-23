import Foundation
import Testing
import AVFoundation
import CoreMedia
import CoreGraphics
import CoreVideo
@testable import ParolaCore

@Suite("Subtitle burn end-to-end")
struct SubtitleBurnTests {
    @Test("Caption pixels appear during a cue and are absent before it")
    func burnRendersCaptionPixels() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-burn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("src.mp4")
        let out = dir.appendingPathComponent("out.mp4")
        try await writeBlackVideo(to: src, width: 320, height: 240, seconds: 2.0)

        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0.5, end: 1.5, text: "BURNED CAPTION")],
            language: "unknown",
            modelName: "test",
            durationSeconds: 2.0
        )
        let reports = ProgressReports()
        try await SubtitleBurner.burn(transcript: transcript, video: src, to: out) { fraction in
            reports.append(fraction)
        }
        #expect(FileManager.default.fileExists(atPath: out.path))
        #expect(OutputMarker.isMarked(out))

        // A short clip can finish between polls, so the callback may never fire; when it does,
        // every report must be a sane, non-decreasing fraction.
        let observed = reports.values
        #expect(observed.allSatisfy { (0.0...1.0).contains($0) })
        #expect(observed == observed.sorted())

        let duringCue = try await brightPixelCount(of: out, atSeconds: 1.0)
        let beforeCue = try await brightPixelCount(of: out, atSeconds: 0.1)

        // The black source has no bright pixels; a white caption at 240p, inside its dark outline, adds about a hundred.
        // CATextLayer's text drew nothing in this export path — the bug this guards against.
        #expect(duringCue > 50)
        #expect(beforeCue == 0)
    }

    @Test("a burn takes an existing file's place only once it is whole; one that can't leaves the file alone and nothing behind")
    func replacesOnlyWhenWhole() async throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("src.mp4")
        try await writeBlackVideo(to: src, width: 320, height: 240, seconds: 1.0)
        let out = dir.appendingPathComponent("out.mp4")
        try Data("an older video".utf8).write(to: out)

        try await SubtitleBurner.burn(transcript: oneCue(), video: src, to: out)
        #expect(try await !AVURLAsset(url: out).loadTracks(withMediaType: .video).isEmpty)
        #expect(OutputMarker.isMarked(out))

        // A folder can't be replaced by a file, so this burn fails at its last step.
        let folder = dir.appendingPathComponent("taken.mp4", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await #expect(throws: (any Error).self) { try await SubtitleBurner.burn(transcript: oneCue(), video: src, to: folder) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["out.mp4", "src.mp4", "taken.mp4"])
    }

    @Test("a sweep removes what a dead process left, and never the file of a burn still running or a file of another name")
    func sweepsAfterACrash() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ended = Process()
        ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()
        let target = dir.appendingPathComponent("out.mp4")
        let left = UnfinishedBurn.file(beside: target, process: ended.processIdentifier)
        let running = UnfinishedBurn.file(beside: target)
        for file in [target, left, running] { try Data("half".utf8).write(to: file) }

        UnfinishedBurn.sweep(dir)

        #expect(!FileManager.default.fileExists(atPath: left.path))
        #expect(FileManager.default.fileExists(atPath: running.path))
        #expect(FileManager.default.fileExists(atPath: target.path))
    }

    @Test("the output keeps a 24 fps source's frame rate")
    func keepsSourceFrameRate() async throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("src.mp4")
        let out = dir.appendingPathComponent("out.mp4")
        try await writeBlackVideo(to: src, width: 320, height: 240, seconds: 1.0, fps: 24)

        try await SubtitleBurner.burn(transcript: oneCue(), video: src, to: out)

        let track = try #require(try await AVURLAsset(url: out).loadTracks(withMediaType: .video).first)
        let rate = try await track.load(.nominalFrameRate)
        #expect(abs(rate - 24) < 0.5, "burned at \(rate) fps")
    }

    @Test("a caption takes the same share of the frame at 720p and at 2160p")
    func captionScalesWithTheFrame() async throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        var ratios: [Double] = []
        for (width, height) in [(1280, 720), (3840, 2160)] {
            let src = dir.appendingPathComponent("src-\(height).mp4")
            let out = dir.appendingPathComponent("out-\(height).mp4")
            try await writeBlackVideo(to: src, width: width, height: height, seconds: 1.0, fps: 24)
            try await SubtitleBurner.burn(transcript: oneCue(), video: src, to: out)
            let image = try await frame(of: out, atSeconds: 0.5, maxHeight: 540)
            ratios.append(Double(brightRowCount(in: image)) / Double(image.height))
        }
        #expect(ratios[0] > 0.02)
        #expect(abs(ratios[0] - ratios[1]) / ratios[0] < 0.2, "caption height share 720p \(ratios[0]) vs 2160p \(ratios[1])")
    }

    @Test("a portrait clip stays portrait, with the caption at the bottom of what plays")
    func rotatedSourceKeepsItsOrientation() async throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("src.mp4")
        let out = dir.appendingPathComponent("out.mp4")
        try await writeBlackVideo(
            to: src, width: 320, height: 240, seconds: 1.0, transform: CGAffineTransform(rotationAngle: .pi / 2)
        )

        try await SubtitleBurner.burn(transcript: oneCue(), video: src, to: out)

        let image = try await frame(of: out, atSeconds: 0.5, maxHeight: 320)
        #expect(image.width == 240)
        #expect(image.height == 320)
        let rows = brightRows(in: image)
        #expect(!rows.isEmpty)
        #expect(rows.allSatisfy { $0 > image.height * 2 / 3 }, "caption rows \(rows.first ?? -1)…\(rows.last ?? -1) of \(image.height)")
    }

    @Test("a long caption on a portrait clip is burned whole, the last of its words included")
    func longCaptionIsBurnedWhole() async throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("src.mp4")
        let out = dir.appendingPathComponent("out.mp4")
        try await writeBlackVideo(to: src, width: 720, height: 1280, seconds: 3.0, fps: 24)
        let text = String(repeating: "every word of this caption has to reach the screen ", count: 6) + "THE END"
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 3, text: text)],
            language: "en", modelName: "test", durationSeconds: 3
        )
        let size = CGSize(width: 720, height: 1280)
        let cues = try SubtitleBurner.cues(
            from: transcript, options: ExportSpec.standard(for: .srt).options,
            metrics: SubtitleBurner.CaptionMetrics(style: SubtitleBurner.Style(), renderSize: size), renderSize: size
        )
        let last = try #require(cues.last)
        #expect(cues.count > 1)
        #expect(last.text.hasSuffix("THE END"))

        try await SubtitleBurner.burn(transcript: transcript, video: src, to: out)

        let image = try await frame(of: out, atSeconds: (last.start + last.end) / 2, maxHeight: 1280)
        let rows = brightRows(in: image)
        #expect(!rows.isEmpty)
        let oneLine = 28.0 * 720 / 1080 * 1.3
        #expect(Double((rows.last ?? 0) - (rows.first ?? 0)) < oneLine * 2.5, "caption spans rows \(rows.first ?? -1)…\(rows.last ?? -1)")
    }

    @Test("renderTextImage rasterizes glyphs and returns nil for empty text")
    func renderTextImageProducesGlyphs() throws {
        let font = Format.cascadingFont(name: "Helvetica-Bold", size: 28, language: "unknown")
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let box = CGSize(width: 240, height: 84)

        let image = try #require(SubtitleBurner.renderTextImage(text: "ABC", font: font, color: white, size: box, scale: 2))
        #expect(image.width == 480)
        #expect(image.height == 168)
        #expect(brightPixelCount(in: image) > 50)

        #expect(SubtitleBurner.renderTextImage(text: "", font: font, color: white, size: box, scale: 2) == nil)
    }
}

private func scratchDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("parola-burn-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func oneCue() -> Transcript {
    Transcript(
        segments: [TranscriptSegment(id: 0, start: 0.2, end: 0.9, text: "Hg SCALED")],
        language: "unknown",
        modelName: "test",
        durationSeconds: 1.0
    )
}

private func frame(of video: URL, atSeconds seconds: Double, maxHeight: CGFloat) async throws -> CGImage {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)
    generator.maximumSize = CGSize(width: maxHeight * 16 / 9, height: maxHeight)
    return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
}

private func brightRowCount(in image: CGImage, threshold: Int = 180) -> Int {
    brightRows(in: image, threshold: threshold).count
}

/// Row indices from the top of the image that hold at least one bright pixel.
private func brightRows(in image: CGImage, threshold: Int = 180) -> [Int] {
    let width = image.width
    let height = image.height
    var data = [UInt8](repeating: 0, count: width * height * 4)
    guard let ctx = CGContext(
        data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return [] }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    var rows: [Int] = []
    for row in 0..<height {
        let base = row * width * 4
        for column in 0..<width {
            let i = base + column * 4
            let luma = (Int(data[i]) * 299 + Int(data[i + 1]) * 587 + Int(data[i + 2]) * 114) / 1000
            if luma > threshold {
                rows.append(row)
                break
            }
        }
    }
    return rows
}

private final class ProgressReports: @unchecked Sendable {
    // NSLock-guarded storage; the burner invokes the callback off the test's task.
    private let lock = NSLock()
    private var storage: [Double] = []

    func append(_ value: Double) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }

    var values: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private func writeBlackVideo(
    to url: URL, width: Int, height: Int, seconds: Double, fps: Int32 = 30, transform: CGAffineTransform = .identity
) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
    )
    input.transform = transform
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)

    let frames = Int(seconds * Double(fps))
    for i in 0..<frames {
        while !input.isReadyForMoreMediaData {
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        guard let pool = adaptor.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        guard let buffer = pb else { continue }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, 0, CVPixelBufferGetBytesPerRow(buffer) * height)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
    }
    input.markAsFinished()
    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
        writer.finishWriting { cont.resume() }
    }
}

private func brightPixelCount(of video: URL, atSeconds seconds: Double) async throws -> Int {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)
    let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    return brightPixelCount(in: image)
}

private func brightPixelCount(in image: CGImage, threshold: Int = 180) -> Int {
    let width = image.width
    let height = image.height
    var data = [UInt8](repeating: 0, count: width * height * 4)
    guard let ctx = CGContext(
        data: &data,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return 0 }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

    var count = 0
    var i = 0
    while i < data.count {
        let luma = (Int(data[i]) * 299 + Int(data[i + 1]) * 587 + Int(data[i + 2]) * 114) / 1000
        if luma > threshold { count += 1 }
        i += 4
    }
    return count
}
