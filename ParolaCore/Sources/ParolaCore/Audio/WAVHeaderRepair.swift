import AVFoundation
import Foundation

/// Rewrites a WAV's size fields from the bytes it really holds, for a take whose writer never closed it.
public enum WAVHeaderRepair {
    /// True when the file opens with audio in it, after fixing its RIFF and data sizes if it didn't.
    @discardableResult
    public static func makeReadable(_ url: URL) -> Bool {
        if hasAudio(url) { return true }
        guard rewriteSizes(url) else { return false }
        return hasAudio(url)
    }

    private static func hasAudio(_ url: URL) -> Bool {
        guard let file = try? AVAudioFile(forReading: url) else { return false }
        return file.length > 0
    }

    private static func rewriteSizes(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forUpdating: url) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 12,
              let head = read(handle, at: 0, count: 12),
              head.prefix(4) == Data("RIFF".utf8), head.suffix(4) == Data("WAVE".utf8) else { return false }
        var offset: UInt64 = 12
        var blockAlign: UInt64 = 1
        var spare: UInt64?
        while offset + 8 <= size, let header = read(handle, at: offset, count: 8) {
            let body = offset + 8
            let declared = UInt64(littleEndian32(header.suffix(4)))
            switch String(decoding: header.prefix(4), as: UTF8.self) {
            case "fmt ":
                if let align = read(handle, at: body + 12, count: 2) {
                    blockAlign = max(1, UInt64(UInt16(align[align.startIndex]) | UInt16(align[align.startIndex + 1]) << 8))
                }
            case "JUNK" where declared >= 28:
                spare = offset
            case "data":
                let audioBytes = (size - body) / blockAlign * blockAlign
                guard audioBytes > 0 else { return false }
                if body + audioBytes - 8 > UInt64(UInt32.max) {
                    return writeLongSizes(handle, audioBytes: audioBytes, frames: audioBytes / blockAlign, dataAt: body, spare: spare)
                }
                return write(handle, UInt32(audioBytes), at: body - 4)
                    && write(handle, UInt32(body + audioBytes - 8), at: 4)
            default:
                break
            }
            offset = body + declared + (declared & 1)
        }
        return false
    }

    /// Past 4 GB, 18 hours of a take, the sizes go where Core Audio puts them when it closes such a file: in the chunk it keeps free for them.
    private static func writeLongSizes(_ handle: FileHandle, audioBytes: UInt64, frames: UInt64, dataAt body: UInt64, spare: UInt64?) -> Bool {
        guard let spare else { return false }
        return write(handle, body + audioBytes - 8, at: spare + 8)
            && write(handle, audioBytes, at: spare + 16)
            && write(handle, frames, at: spare + 24)
            && write(handle, UInt32(0), at: spare + 32)
            && write(handle, UInt32.max, at: body - 4)
            && write(handle, Data("ds64".utf8), at: spare)
            && write(handle, UInt32.max, at: 4)
            && write(handle, Data("BW64".utf8), at: 0)
    }

    private static func read(_ handle: FileHandle, at offset: UInt64, count: Int) -> Data? {
        guard (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.read(upToCount: count), data.count == count else { return nil }
        return data
    }

    private static func write(_ handle: FileHandle, _ value: some FixedWidthInteger, at offset: UInt64) -> Bool {
        write(handle, withUnsafeBytes(of: value.littleEndian) { Data($0) }, at: offset)
    }

    private static func write(_ handle: FileHandle, _ data: Data, at offset: UInt64) -> Bool {
        (try? handle.seek(toOffset: offset)) != nil && (try? handle.write(contentsOf: data)) != nil
    }

    private static func littleEndian32(_ bytes: Data) -> UInt32 {
        bytes.enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
    }
}
