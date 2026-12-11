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

extension TestVideo {
    /// Lengthens the sound track's edit by `seconds` of movie time without adding sound, so the movie says the sound runs on
    /// past what is stored.
    public static func stretchSoundEdit(in url: URL, by seconds: Double) throws {
        var bytes = [UInt8](try Data(contentsOf: url))
        var scale = 0
        boxes(in: bytes, from: 0, to: bytes.count) { type, start, _ in if type == "mvhd" { scale = word(bytes, start + 20) } }
        var edits: [Int] = []
        boxes(in: bytes, from: 0, to: bytes.count) { type, start, size in
            guard type == "trak" else { return }
            var sound = false
            var list: Int?
            boxes(in: bytes, from: start + 8, to: start + size) { inner, at, _ in
                if inner == "hdlr", String(bytes: bytes[at + 16..<at + 20], encoding: .ascii) == "soun" { sound = true }
                if inner == "elst" { list = at }
            }
            if sound, let list { edits.append(list) }
        }
        guard scale > 0, edits.count == 1, let list = edits.first else { throw Failure.writer("no sound edit") }
        setWord(&bytes, list + 16, word(bytes, list + 16) + Int((seconds * Double(scale)).rounded()))
        try Data(bytes).write(to: url)
    }

    /// Rewrites the colour primaries code of the picture's `colr` box, as files from other writers can carry.
    public static func retagColourPrimaries(in url: URL, code: UInt16) throws {
        var bytes = [UInt8](try Data(contentsOf: url))
        var found = false
        boxes(in: bytes, from: 0, to: bytes.count) { type, start, _ in
            guard type == "colr", ["nclx", "nclc"].contains(String(bytes: bytes[start + 8..<start + 12], encoding: .ascii) ?? "") else { return }
            bytes[start + 12] = UInt8(code >> 8)
            bytes[start + 13] = UInt8(code & 0xFF)
            found = true
        }
        guard found else { throw Failure.writer("no colour box") }
        try Data(bytes).write(to: url)
    }

    private static func word(_ bytes: [UInt8], _ at: Int) -> Int {
        Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
    }

    private static func setWord(_ bytes: inout [UInt8], _ at: Int, _ value: Int) {
        for index in 0..<4 { bytes[at + index] = UInt8((value >> (24 - 8 * index)) & 0xFF) }
    }

    /// Walks the boxes between `from` and `to` and into the ones that hold others, down to a picture's sample entry.
    private static func boxes(in bytes: [UInt8], from: Int, to: Int, _ visit: (String, Int, Int) -> Void) {
        var at = from
        while at + 8 <= to {
            let size = word(bytes, at)
            let type = String(bytes: bytes[at + 4..<at + 8], encoding: .ascii) ?? ""
            guard size >= 8, at + size <= to else { return }
            visit(type, at, size)
            switch type {
            case "moov", "trak", "edts", "mdia", "minf", "stbl": boxes(in: bytes, from: at + 8, to: at + size, visit)
            case "stsd": boxes(in: bytes, from: at + 16, to: at + size, visit)
            case "avc1", "hvc1": boxes(in: bytes, from: at + 86, to: at + size, visit)
            default: break
            }
            at += size
        }
    }
}
