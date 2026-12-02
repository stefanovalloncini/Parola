import AVFoundation
import CoreMedia
import Foundation

/// The clock a camera or an editor writes into a video's timecode track.
public enum MediaTimecode {
    /// Where the file's timecode track starts, in seconds as the timecode reads (01:00:00:00 is 3600), or nil when the
    /// file has no timecode track or it can't be read.
    public static func start(of url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .timecode).first,
              let format = try? await track.load(.formatDescriptions).first else { return nil }
        let subtype = CMFormatDescriptionGetMediaSubType(format)
        let width: Int
        switch subtype {
        case kCMTimeCodeFormatType_TimeCode32: width = 4
        case kCMTimeCodeFormatType_TimeCode64: width = 8
        default: return nil
        }
        guard let frames = firstFrame(of: track, in: asset, width: width), frames >= 0 else { return nil }
        let quanta = CMTimeCodeFormatDescriptionGetFrameQuanta(format)
        guard quanta > 0 else { return nil }
        let dropFrame = CMTimeCodeFormatDescriptionGetTimeCodeFlags(format) & kCMTimeCodeFlag_DropFrame != 0
        return labelSeconds(frames: frames, quanta: Int64(quanta), dropFrame: dropFrame)
    }

    /// Only QuickTime and MPEG-4 files hold a timecode track, so nothing else is opened to look for one.
    public static func mayCarryTimecode(_ url: URL) -> Bool {
        ["mov", "mp4", "m4v", "qt"].contains(url.pathExtension.lowercased())
    }

    /// Seconds as a timecode label reads for a count of frames: drop-frame clocks skip frame numbers so the label keeps up
    /// with the wall clock, two a minute at 30 (four at 60) except every tenth minute.
    static func labelSeconds(frames: Int64, quanta: Int64, dropFrame: Bool) -> Double {
        guard dropFrame, quanta % 30 == 0 else { return Double(frames) / Double(quanta) }
        let dropped = quanta / 15
        let perTenMinutes = quanta * 600 - dropped * 9
        let perMinute = quanta * 60 - dropped
        let tens = frames / perTenMinutes
        let rest = frames % perTenMinutes
        var labelled = frames + dropped * 9 * tens
        if rest > dropped { labelled += dropped * ((rest - dropped) / perMinute) }
        return Double(labelled) / Double(quanta)
    }

    private static func firstFrame(of track: AVAssetTrack, in asset: AVURLAsset, width: Int) -> Int64? {
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        defer { reader.cancelReading() }
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample), CMBlockBufferGetDataLength(block) >= width else { continue }
            var bytes = [UInt8](repeating: 0, count: width)
            guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: width, destination: &bytes) == kCMBlockBufferNoErr else {
                return nil
            }
            let value = bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            return width == 4 ? Int64(Int32(bitPattern: UInt32(truncatingIfNeeded: value))) : Int64(bitPattern: value)
        }
        return nil
    }
}
