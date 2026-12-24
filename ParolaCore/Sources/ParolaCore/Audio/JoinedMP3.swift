import Foundation

/// MP3 files put one behind the other, as `cat` and simple joiners do: the first one's header names its own length alone, and macOS stops there.
enum JoinedMP3 {
    /// The bytes of the header frame that ends the file too early; nil for any file whose sound stops where its header says.
    static func shortHeader(in url: URL) -> Range<UInt64>? {
        guard let handle = try? FileHandle(forReadingFrom: url), let size = try? handle.seekToEnd() else { return nil }
        defer { try? handle.close() }
        func bytes(at offset: UInt64, count: Int) -> [UInt8] {
            guard (try? handle.seek(toOffset: offset)) != nil, let data = try? handle.read(upToCount: count) else { return [] }
            return [UInt8](data)
        }
        let start = tagLength(bytes(at: 0, count: 10))
        let head = bytes(at: start, count: 256)
        guard let first = Frame(head), let promised = first.promisedBytes(head) else { return nil }
        var next = start + promised
        guard promised > 0, next < size else { return nil }
        if bytes(at: next, count: 3) == Array("TAG".utf8) { next += 128 }
        next += tagLength(bytes(at: next, count: 10))
        guard let following = Frame(bytes(at: next, count: 256)), following.sampleRate == first.sampleRate, next + UInt64(following.length) < size else { return nil }
        return start..<start + UInt64(first.length)
    }

    /// Copies the file without `header`, so macOS counts its frames instead.
    static func write(_ url: URL, without header: Range<UInt64>, to output: URL, stop: LoudnessPeaks.StopFlag) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        try Data().write(to: output)
        let copy = try FileHandle(forWritingTo: output)
        defer { try? copy.close() }
        if let tags = try input.read(upToCount: Int(header.lowerBound)) { try copy.write(contentsOf: tags) }
        try input.seek(toOffset: header.upperBound)
        var more = true
        while more {
            if stop.isStopped { throw CancellationError() }
            more = try autoreleasepool {
                guard let data = try input.read(upToCount: 1 << 20), !data.isEmpty else { return false }
                try copy.write(contentsOf: data)
                return true
            }
        }
    }

    /// An ID3v2 tag stores its size seven bits to a byte.
    private static func tagLength(_ bytes: [UInt8]) -> UInt64 {
        guard bytes.count == 10, bytes.starts(with: Array("ID3".utf8)) else { return 0 }
        return 10 + bytes[6..<10].reduce(0) { $0 << 7 | UInt64($1 & 0x7F) } + (bytes[5] & 0x10 != 0 ? 10 : 0)
    }

    private struct Frame {
        let length: Int
        let sampleRate: Int
        /// Where a layer III frame's sound data starts, which is where an encoder writes its Xing or Info header.
        private let headerOffset: Int

        init?(_ bytes: [UInt8]) {
            guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] & 0xE6 == 0xE2 else { return nil }
            let version = bytes[1] >> 3 & 3, rate = Int(bytes[2] >> 2 & 3), bits = Int(bytes[2] >> 4)
            guard version != 1, rate < 3, bits > 0, bits < 15 else { return nil }
            let isFirst = version == 3
            sampleRate = [44_100, 48_000, 32_000][rate] / (isFirst ? 1 : version == 2 ? 2 : 4)
            let kilobits = isFirst
                ? [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
                : [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
            length = (isFirst ? 144_000 : 72_000) * kilobits[bits - 1] / sampleRate + Int(bytes[2] >> 1 & 1)
            let isMono = bytes[3] >> 6 == 3
            headerOffset = 4 + (isFirst ? (isMono ? 17 : 32) : (isMono ? 9 : 17))
        }

        /// How long the encoder says the file is, header frame included; nil without such a header.
        func promisedBytes(_ bytes: [UInt8]) -> UInt64? {
            guard bytes.count >= headerOffset + 16 else { return nil }
            let tag = Array(bytes[headerOffset..<headerOffset + 4])
            guard tag == Array("Xing".utf8) || tag == Array("Info".utf8), bytes[headerOffset + 7] & 3 == 3 else { return nil }
            return bytes[headerOffset + 12..<headerOffset + 16].reduce(0) { $0 << 8 | UInt64($1) }
        }
    }
}
