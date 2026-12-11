import AVFoundation
import Foundation

extension TestVideo {
    /// Overwrites the stored bytes of the first frame that isn't a keyframe, from the `index`th in decode order on, so it
    /// no longer decodes; the file's layout and its sound stay as they were.
    public static func damageFrame(in url: URL, from index: Int) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
              let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder() else { throw Failure.writer("no picture") }
        var position = 0
        var range: AVSampleCursorStorageRange?
        repeat {
            if position >= index, !cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue {
                range = cursor.currentSampleStorageRange
                break
            }
            position += 1
        } while cursor.stepInDecodeOrder(byCount: 1) == 1
        guard let range, range.length > 4 else { throw Failure.writer("no frame to damage") }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(range.offset + 4))
        try handle.write(contentsOf: Data(repeating: 0xFF, count: Int(range.length) - 4))
    }
}
