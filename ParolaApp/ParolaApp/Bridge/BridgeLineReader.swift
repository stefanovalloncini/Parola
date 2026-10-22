import Foundation

/// Cuts what a connection sends into lines. Each byte is scanned once, and a line longer than `limit` bytes is an error.
struct BridgeLineReader {
    struct LineTooLong: Error {}

    static let defaultLimit = 16 * 1024 * 1024

    private let limit: Int
    private var buffer = Data()
    private var lineStart = 0
    private var scanned = 0

    init(limit: Int = BridgeLineReader.defaultLimit) {
        self.limit = limit
    }

    mutating func append(_ data: Data) {
        buffer.append(data)
    }

    /// The next non-empty line without its newline, or nil when the bytes so far hold no complete one.
    mutating func nextLine() throws -> Data? {
        while let newline = nextNewline() {
            guard newline - lineStart <= limit else { throw LineTooLong() }
            let line = buffer.subdata(in: lineStart..<newline)
            lineStart = newline + 1
            scanned = lineStart
            if !line.isEmpty { return line }
        }
        guard buffer.count - lineStart <= limit else { throw LineTooLong() }
        dropConsumed()
        return nil
    }

    private mutating func nextNewline() -> Int? {
        let end = buffer.count
        guard scanned < end else { return nil }
        let from = scanned
        let found: Int? = buffer.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress, let hit = memchr(base + from, 0x0A, end - from) else { return nil }
            return base.distance(to: UnsafeRawPointer(hit))
        }
        scanned = found ?? end
        return found
    }

    private mutating func dropConsumed() {
        if lineStart == buffer.count {
            buffer = Data()
            scanned = 0
        } else if lineStart > 0 {
            buffer.removeSubrange(0..<lineStart)
            scanned -= lineStart
        }
        lineStart = 0
    }
}
