#if os(macOS)
import Foundation

/// Checks a zip's table of contents before anything is extracted, and the folder it was extracted into afterwards.
/// Only regular files and folders that stay inside that folder pass.
enum ArchiveGuard {
    private static let maxEntries = 10_000
    private static let maxUnpackedBytes = 1 << 30

    /// Reads the central directory alone: names, kinds and sizes. Anything it can't read counts as unsafe.
    static func isSafe(_ archive: URL) -> Bool {
        guard let directory = centralDirectory(of: archive) else { return false }
        let bytes = directory.bytes
        var position = 0
        var unpacked = 0
        for _ in 0..<directory.count {
            guard position + 46 <= bytes.count, littleEndian(bytes, position, 4) == 0x0201_4B50 else { return false }
            let flags = littleEndian(bytes, position + 8, 2)
            let method = littleEndian(bytes, position + 10, 2)
            let nameLength = littleEndian(bytes, position + 28, 2)
            let trailing = littleEndian(bytes, position + 30, 2) + littleEndian(bytes, position + 32, 2)
            let attributes = littleEndian(bytes, position + 38, 4)
            guard position + 46 + nameLength + trailing <= bytes.count, flags & 1 == 0, method == 0 || method == 8 else {
                return false
            }
            let nameBytes = Array(bytes[(position + 46)..<(position + 46 + nameLength)])
            guard isInsideFolder(nameBytes) else { return false }
            let madeOnUnix = bytes[position + 5] == 3
            let kind = madeOnUnix ? (attributes >> 16) & 0xF000 : 0
            guard kind == 0 || kind == 0x8000 || kind == 0x4000 else { return false }
            unpacked += littleEndian(bytes, position + 24, 4)
            guard unpacked <= maxUnpackedBytes else { return false }
            position += 46 + nameLength + trailing
        }
        return position == bytes.count
    }

    /// Whether `folder` holds only regular files and folders, each of which resolves to a place inside it.
    /// A file's quarantine mark, if it has one, is removed on the way.
    static func holdsOnlyFilesAndFolders(in folder: URL) -> Bool {
        let inside = folder.resolvingSymlinksInPath().path + "/"
        guard let names = try? FileManager.default.subpathsOfDirectory(atPath: folder.path) else { return false }
        for name in names {
            let path = folder.path + "/" + name
            var info = stat()
            guard lstat(path, &info) == 0 else { return false }
            let kind = info.st_mode & S_IFMT
            guard kind == S_IFREG || kind == S_IFDIR,
                  URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(inside)
            else { return false }
            if kind == S_IFREG { removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW) }
        }
        return true
    }

    private static func isInsideFolder(_ nameBytes: [UInt8]) -> Bool {
        guard !nameBytes.isEmpty, !nameBytes.contains(0), nameBytes.first != UInt8(ascii: "/"),
              let name = String(bytes: nameBytes, encoding: .utf8)
        else { return false }
        return !name.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    private static func centralDirectory(of archive: URL) -> (bytes: [UInt8], count: Int)? {
        guard let handle = try? FileHandle(forReadingFrom: archive) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        let tailLength = min(end, 65_557)
        guard (try? handle.seek(toOffset: end - tailLength)) != nil,
              let tail = (try? handle.read(upToCount: Int(tailLength))).flatMap({ $0 }).map({ [UInt8]($0) }), tail.count == Int(tailLength)
        else { return nil }
        guard let record = (0...max(0, tail.count - 22)).reversed().first(where: { index in
            index + 22 <= tail.count && littleEndian(tail, index, 4) == 0x0605_4B50
                && index + 22 + littleEndian(tail, index + 20, 2) == tail.count
        }) else { return nil }
        let count = littleEndian(tail, record + 10, 2)
        let size = littleEndian(tail, record + 12, 4)
        let offset = littleEndian(tail, record + 16, 4)
        let isZip64 = count == 0xFFFF || size == 0xFFFF_FFFF || offset == 0xFFFF_FFFF
        guard !isZip64, count > 0, count <= maxEntries, size <= 16 << 20, UInt64(offset + size) <= end,
              (try? handle.seek(toOffset: UInt64(offset))) != nil,
              let directory = (try? handle.read(upToCount: size)).flatMap({ $0 }).map({ [UInt8]($0) }), directory.count == size
        else { return nil }
        return (directory, count)
    }

    private static func littleEndian(_ bytes: [UInt8], _ index: Int, _ length: Int) -> Int {
        (0..<length).reduce(0) { $0 | Int(bytes[index + $1]) << (8 * $1) }
    }
}
#endif
