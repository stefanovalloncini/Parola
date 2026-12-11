import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

extension TestVideo {
    /// What a movie holds, read back the way a player shows it.
    public struct Readout: Sendable {
        public struct Frame: Sendable, Equatable {
            public let number: Int
            public let seconds: Double

            public init(number: Int, seconds: Double) {
                self.number = number
                self.seconds = seconds
            }
        }

        public var videoTracks = 0
        public var audioTracks = 0
        /// Every video sample stored in the file, shown or not.
        public var storedFrames = 0
        public var frames: [Frame] = []
        public var clicks: [Double] = []
        public var soundSeconds = 0.0
        public var soundStart = 0.0
    }

    // An AVAssetTrack is immutable once loaded, and only the one read that loaded it touches it.
    private struct Tracks: @unchecked Sendable {
        let video: [AVAssetTrack]
        let audio: [AVAssetTrack]
    }

    /// The decoding runs on a dispatch thread, for the same reason `write` does.
    public static func read(_ url: URL) async throws -> Readout {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = Tracks(video: try await asset.loadTracks(withMediaType: .video), audio: try await asset.loadTracks(withMediaType: .audio))
        let soundStart = try await tracks.audio.first?.load(.timeRange).start.seconds ?? 0
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    var out = Readout()
                    out.videoTracks = tracks.video.count
                    out.audioTracks = tracks.audio.count
                    out.soundStart = soundStart
                    if let track = tracks.video.first {
                        out.storedFrames = storedSamples(of: track)
                        out.frames = try frames(of: track, in: asset)
                    }
                    if let track = tracks.audio.first {
                        (out.clicks, out.soundSeconds) = try sound(of: track, in: asset)
                    }
                    return out
                })
            }
        }
    }

    private static func storedSamples(of track: AVAssetTrack) -> Int {
        guard let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder() else { return 0 }
        var count = 1
        while cursor.stepInDecodeOrder(byCount: 1) == 1 { count += 1 }
        return count
    }

    private static func frames(of track: AVAssetTrack, in asset: AVURLAsset) throws -> [Readout.Frame] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        reader.add(output)
        reader.startReading()
        var frames: [Readout.Frame] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            frames.append(Readout.Frame(number: number(in: buffer), seconds: CMSampleBufferGetPresentationTimeStamp(sample).seconds))
        }
        guard reader.status == .completed else { throw reader.error ?? Failure.writer("read") }
        return frames
    }

    /// The frame number a picture carries, read from a still such as an image generator makes.
    public static func number(in image: CGImage) -> Int {
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0
        ), let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return -1 }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let block = image.width / 16
        let row = image.height / 16
        var value = 0
        for bit in 0..<blocks {
            value = value << 1 | (data[row * context.bytesPerRow + bit * block + block / 2] > 128 ? 1 : 0)
        }
        return value
    }

    private static func number(in buffer: CVPixelBuffer) -> Int {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self) else { return -1 }
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let block = width / 16
        let y = height / 16
        var value = 0
        for bit in 0..<blocks {
            value = value << 1 | (luma[y * row + bit * block + block / 2] > 128 ? 1 : 0)
        }
        return value
    }

    private static func sound(of track: AVAssetTrack, in asset: AVURLAsset) throws -> ([Double], Double) {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: soundRate,
        ])
        reader.add(output)
        reader.startReading()
        var clicks: [Double] = []
        var index = 0
        var last = Int.min / 2
        var first: Double?
        while let sample = output.copyNextSampleBuffer() {
            if first == nil { first = CMSampleBufferGetPresentationTimeStamp(sample).seconds }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let count = CMBlockBufferGetDataLength(block) / 4
            var values = [Float](repeating: 0, count: count)
            values.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 4, destination: $0.baseAddress!) }
            for offset in 0..<count where abs(values[offset]) > 0.3 && index + offset - last > 4_800 {
                last = index + offset
                clicks.append((first ?? 0) + Double(last) / soundRate)
            }
            index += count
        }
        guard reader.status == .completed else { throw reader.error ?? Failure.writer("read") }
        return (clicks, Double(index) / soundRate)
    }
}
